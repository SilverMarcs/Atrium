import Foundation

nonisolated struct T3Request<Request: Encodable>: Encodable {
    let id: UUID
    let key: UUID?
    let request: Request
}
