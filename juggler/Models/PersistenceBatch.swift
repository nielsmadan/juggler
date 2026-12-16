final class PersistenceBatch {
    private var depth = 0
    private var needsWrite = false

    func withBatch(_ update: () -> Void, flush: () -> Void) {
        depth += 1
        defer {
            depth -= 1
            if depth == 0, needsWrite {
                needsWrite = false
                flush()
            }
        }
        update()
    }

    func write(_ persist: () -> Void) {
        guard depth == 0 else {
            needsWrite = true
            return
        }
        persist()
    }
}
