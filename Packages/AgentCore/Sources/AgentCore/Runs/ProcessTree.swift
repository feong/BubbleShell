import Darwin
import Foundation

enum ProcessTree {
    /// pid 是不是 root 启动的：在同一个进程组里，或者一路往上数能数到 root。
    static func contains(_ pid: pid_t, under root: pid_t) -> Bool {
        guard pid > 1, root > 1 else { return false }
        if pid == root || getpgid(pid) == root { return true }
        var current = pid
        for _ in 0..<64 {
            guard let parent = parent(of: current), parent > 1 else { return false }
            if parent == root { return true }
            current = parent
        }
        return false
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }
}
