import AppKit
import Observation

/// Keep agent commands running, but let the host answer clients first when CPUs are saturated.
@MainActor
@Observable
final class AgentLoad {
    /// How many processes run at lower priority.
    private(set) var count = 0
    /// Only warn clients about sustained severe pressure. Short bursts still
    /// lower command priority to keep the host responsive.
    private(set) var isOverloaded = false
    @ObservationIgnored private var consecutiveSamples = 0
    @ObservationIgnored private var lowered: Set<Worker> = []
    @ObservationIgnored private var monitor: Task<Void, Never>?

    func start(roots: @escaping @MainActor () -> [pid_t]) {
        monitor = Task { [weak self] in
            var previous = CPU.read()
            var sample: Sample?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { return }
                let cpu = CPU.read()
                defer { previous = cpu }
                let pressure = cpu?.pressure(since: previous) ?? .normal
                updateWarning(pressure)
                guard pressure.isSaturated || (pressure == .busy && sample != nil) else {
                    sample = nil
                    restore()
                    continue
                }
                let next = await Sample.read(roots: roots().filter(Worker.isProvider))
                guard !Task.isCancelled else { return }
                if let sample {
                    adjust(next, since: sample)
                }
                sample = next
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func stop() {
        monitor?.cancel()
        restore()
    }

    /// At three seconds per sample, warn after 30 seconds of severe pressure.
    /// Six seconds below that level clears the warning, even if commands
    /// still run at lower priority while the CPU is busy.
    func updateWarning(_ pressure: CPU.Pressure) {
        let severe = pressure == .severe
        consecutiveSamples = severe == isOverloaded ? 0 : consecutiveSamples + 1
        if consecutiveSamples >= (severe ? 10 : 2) {
            isOverloaded = severe
            consecutiveSamples = 0
        }
    }

    private func restore() {
        for worker in lowered { worker.restore() }
        lowered.removeAll()
        if count != 0 { count = 0 }
    }

    private func adjust(_ now: Sample, since previous: Sample) {
        // CPU time and mach_absolute_time use the same units. Ignore idle shells
        // and helpers that used less than a tenth of one core over the interval.
        let minimum = (now.at - previous.at) / 10
        let busy = Set(now.time.compactMap { worker, time -> Worker? in
            guard let last = previous.time[worker], time > last + minimum else { return nil }
            return worker
        })
        for worker in lowered.subtracting(busy) {
            worker.restore()
            lowered.remove(worker)
        }
        for worker in busy.subtracting(lowered) where worker.lower() {
            lowered.insert(worker)
        }
        if count != lowered.count { count = lowered.count }
    }

    nonisolated struct CPU {
        let idle: UInt32
        let total: UInt32
        let loadPerCore: Double

        static func read() -> CPU? {
            var info = host_cpu_load_info()
            var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                    host_statistics(host, HOST_CPU_LOAD_INFO, $0, &size)
                }
            }
            var load = 0.0
            guard result == KERN_SUCCESS, getloadavg(&load, 1) == 1 else { return nil }
            let (user, system, idle, nice) = info.cpu_ticks
            return CPU(idle: idle, total: user &+ system &+ idle &+ nice,
                       loadPerCore: load / Double(ProcessInfo.processInfo.activeProcessorCount))
        }

        enum Pressure {
            case normal, busy, elevated, severe

            /// Lower command priority before contention warrants a warning.
            var isSaturated: Bool { self == .elevated || self == .severe }
        }

        // A high load average can linger after a build. Require low idle time too.
        func pressure(since previous: CPU?) -> Pressure {
            guard let previous else { return .normal }
            let elapsed = total &- previous.total
            guard elapsed > 0 else { return .normal }
            let free = Double(idle &- previous.idle) / Double(elapsed)
            if free < 0.10 && loadPerCore >= 1.5 {
                return loadPerCore >= 3 ? .severe : .elevated
            }
            if free < 0.20 && loadPerCore >= 1 { return .busy }
            return .normal
        }
    }

    /// A PID may be reused between sampling and changing or restoring priority.
    nonisolated struct Worker: Hashable {
        let pid: pid_t
        let started: UInt64

        init(_ info: proc_bsdinfo) {
            pid = pid_t(info.pbi_pid)
            started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        }

        // Darwin background tasks have base priority 4. Leave existing policy alone.
        private static let backgroundPriority = 4

        func lower() -> Bool {
            guard let info = Self.info(pid), Worker(info.pbsd) == self,
                  info.ptinfo.pti_priority > Self.backgroundPriority else { return false }
            return setpriority(PRIO_DARWIN_PROCESS, id_t(pid), PRIO_DARWIN_BG) == 0
        }

        func restore() {
            guard let info = Self.info(pid), Worker(info.pbsd) == self else { return }
            guard setpriority(PRIO_DARWIN_PROCESS, id_t(pid), 0) == 0 else { return }
            // Only leaf processes are lowered. A child forked since then inherits
            // the policy and needs its own reset, after its parent is back to normal.
            for child in Self.children(of: pid) where child.ptinfo.pti_priority == Self.backgroundPriority {
                Worker(child.pbsd).restore()
            }
        }

        // Provider lists can outlive a disconnected agent. A recycled PID must
        // never turn an unrelated application into a source of work to lower.
        static func isProvider(_ pid: pid_t) -> Bool {
            var name = [CChar](repeating: 0, count: 64)
            guard pid > 1, proc_name(pid, &name, UInt32(name.count)) > 0 else { return false }
            return AgentProviderDefinition.processNames.contains(String(cString: name))
        }

        static func children(of pid: pid_t) -> [proc_taskallinfo] {
            guard pid > 1 else { return [] }
            var children = [pid_t](repeating: 0, count: 256)
            let n = proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.stride))
            guard n > 0 else { return [] }
            return children.prefix(Int(n)).compactMap { child in
                guard child != getpid(), let info = info(child), info.pbsd.pbi_ppid == pid else { return nil }
                return info
            }
        }

        static func info(_ pid: pid_t) -> proc_taskallinfo? {
            var info = proc_taskallinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size,
                  info.pbsd.pbi_uid == getuid() else { return nil }
            return info
        }
    }

    nonisolated struct Sample {
        let at = mach_absolute_time()
        var time: [Worker: UInt64] = [:]

        /// Only walk the connected agents' children, never the servers themselves.
        @concurrent static func read(roots: [pid_t]) async -> Sample {
            var sample = Sample()
            var pending = roots.flatMap(Worker.children(of:))
            var seen = Set(roots)
            while let info = pending.popLast(), !Task.isCancelled {
                let worker = Worker(info.pbsd)
                guard seen.insert(worker.pid).inserted else { continue }
                let children = Worker.children(of: worker.pid)
                if children.isEmpty {
                    sample.time[worker] = info.ptinfo.pti_total_user + info.ptinfo.pti_total_system
                } else {
                    pending += children
                }
            }
            return sample
        }
    }
}
