import Foundation
import Darwin

// v99 (tâche 1) : mesures du processus ajoutées à chaque enregistrement de durée de boucle. Aucune valeur de repli :
// en cas d'échec de la lecture, le résultat est nil.

public enum ProcessResources {
    /// Empreinte mémoire `phys_footprint` du processus, en octets.
    public static func memoryFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        // Le noyau peut renvoyer une structure plus courte (version plus ancienne) : le champ doit être couvert.
        let footprintEnd = (MemoryLayout<task_vm_info_data_t>.offset(of: \.phys_footprint) ?? Int.max)
            / MemoryLayout<natural_t>.size + MemoryLayout<UInt64>.size / MemoryLayout<natural_t>.size
        guard result == KERN_SUCCESS, Int(count) >= footprintEnd else { return nil }
        return UInt64(info.phys_footprint)
    }

    /// Temps processeur cumulé du processus (utilisateur plus système), en secondes.
    public static func cpuSeconds() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
