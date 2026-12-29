import Foundation
import SQLite3

/// Optional fast path for local paginated history. The API supplies the
/// visible turn IDs and revision. Never discover threads or branches here.
/// If the schema, projection revision or visibility differs, use the API.
nonisolated enum CodexSavedItems {
    @concurrent static func turn(home: URL, thread: String, item: String) async -> String? {
        let url = home.appending(path: "thread_history_1.sqlite")
        var db: OpaquePointer?
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        let sql = "SELECT turn_id FROM thread_items WHERE thread_id=?1 AND item_id=?2 LIMIT 1"
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_text(statement, 1, thread, -1, copy) == SQLITE_OK,
              sqlite3_bind_text(statement, 2, item, -1, copy) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: value)
    }

    @concurrent static func read(home: URL, thread: String, turns: [String], revision: String) async -> [String: Data] {
        let url = home.appending(path: "thread_history_1.sqlite")
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard !turns.isEmpty, !revision.isEmpty,
              sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return [:] }
        // Exclude opaque bodies at the source. A command can contain an
        // entire generated script, duplicated again in commandActions.
        let sql = """
            SELECT CASE i.item_type
              WHEN 'userMessage' THEN json_object('id',i.item_id,'type',i.item_type,'content',(
                SELECT json_group_array(json_object('type',json_extract(value,'$.type'),
                  'text',json_extract(value,'$.text'),'path',json_extract(value,'$.path'),
                  'imageRef',json_extract(value,'$.imageRef')))
                FROM json_each(i.item_json,'$.content')))
              WHEN 'commandExecution' THEN json_object('id',i.item_id,'type',i.item_type,
                'command',substr(json_extract(i.item_json,'$.command'),1,512))
              WHEN 'imageGeneration' THEN json_object('id',i.item_id,'type',i.item_type,
                'status',json_extract(i.item_json,'$.status'),'savedPath',json_extract(i.item_json,'$.savedPath'))
              WHEN 'fileChange' THEN json_object('id',i.item_id,'type',i.item_type,
                'path',json_extract(i.item_json,'$.changes[0].path'))
              WHEN 'webSearch' THEN json_object('id',i.item_id,'type',i.item_type,
                'query',json_extract(i.item_json,'$.query'))
              WHEN 'mcpToolCall' THEN json_remove(i.item_json,'$.result','$.error','$.appContext','$.mcpAppUi')
              ELSE i.item_json END
            FROM thread_items i JOIN thread_history_projection_state s ON s.thread_id = i.thread_id
            WHERE i.thread_id=?1 AND i.turn_id=?2 AND s.items_revision=?3
              AND s.items_revision_byte_offset=s.next_rollout_byte_offset
              AND i.item_type NOT IN ('reasoning','sleep')
            ORDER BY i.rollout_ordinal
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, thread, -1, copy)
        sqlite3_bind_text(statement, 3, revision, -1, copy)
        var pages: [String: Data] = [:]
        for turn in turns {
            sqlite3_reset(statement)
            sqlite3_bind_text(statement, 2, turn, -1, copy)
            var rows = Data([91])
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                guard !Task.isCancelled, let bytes = sqlite3_column_text(statement, 0) else { return [:] }
                let count = Int(sqlite3_column_bytes(statement, 0))
                guard rows.count + count < 2 * 1024 * 1024 else { break }
                if rows.count > 1 { rows.append(44) }
                rows.append(bytes, count: count)
                status = sqlite3_step(statement)
            }
            if status == SQLITE_DONE, rows.count > 1 {
                rows.append(93)
                pages[turn] = rows
            }
        }
        return pages
    }
}
