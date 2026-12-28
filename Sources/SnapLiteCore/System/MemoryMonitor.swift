import Darwin
import Foundation

public enum MemoryMonitor {
    /// Returns the current process physical memory footprint in megabytes (matching Activity Monitor "Memory").
    public static func currentFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1_048_576.0
    }

    /// Returns another process's physical memory footprint in megabytes (returns 0 if exited or inaccessible).
    public static func processFootprintMB(pid: Int32) -> Double {
        guard pid > 0 else { return 0 }
        var usage = rusage_info_v4()
        let ret = withUnsafeMutablePointer(to: &usage) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePtr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rusagePtr)
            }
        }
        guard ret == 0 else { return 0 }
        return Double(usage.ri_phys_footprint) / 1_048_576.0
    }

    public static func formattedMB(_ mb: Double) -> String {
        if mb < 0.5 {
            return "0 MB"
        }
        return String(format: "%.0f MB", mb.rounded())
    }
}
