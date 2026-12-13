import Foundation

// Il riepilogo per il widget (spazio liberato nel mese, dischi esterni): logica pura, lato app.
// NON è compilato dentro il widget (che riceve solo i numeri già pronti in WidgetSnapshot).

public enum WidgetSummary {
    /// Frazione libera sotto la quale un disco esterno è «quasi pieno» (come l'avviso dei Dischi).
    public static let lowSpaceFraction = 0.10

    /// Byte finiti nel Cestino nel mese di `now`: record NON ripristinati, con data nello stesso
    /// mese di calendario e almeno un movimento verso il Cestino.
    /// I record parzialmente ripristinati contano per intero (`bytes` non viene mai ridotto):
    /// approssimazione accettata.
    public static func trashedBytesThisMonth(records: [OperationRecord], now: Date,
                                             calendar: Calendar) -> Int64 {
        records
            .filter { record in
                !record.restored
                    && calendar.isDate(record.date, equalTo: now, toGranularity: .month)
                    && record.moves.contains(where: { $0.toTrash })
            }
            .reduce(Int64(0)) { sum, record in
                // Un record alterato a mano non deve far traboccare la somma.
                let (total, overflow) = sum.addingReportingOverflow(max(0, record.bytes))
                return overflow ? Int64.max : total
            }
    }

    /// Un volume montato, già filtrato da chi raccoglie. Totale assente o 0: niente allerta,
    /// ma conta fra i dischi collegati.
    public struct VolumeInfo: Sendable, Equatable {
        public let name: String
        public let freeBytes: Int64?
        public let totalBytes: Int64?

        public init(name: String, freeBytes: Int64?, totalBytes: Int64?) {
            self.name = name
            self.freeBytes = freeBytes
            self.totalBytes = totalBytes
        }
    }

    /// Quanti dischi e, se c'è, l'allerta sul più pieno: il volume con la frazione libera più bassa,
    /// solo se sotto `lowSpaceFraction` (strettamente). Frazione = max(0, libero) / totale.
    public static func disksSummary(_ volumes: [VolumeInfo]) -> (count: Int, alert: WidgetSnapshot.DiskAlert?) {
        var fullest: (fraction: Double, alert: WidgetSnapshot.DiskAlert)?
        for volume in volumes {
            guard let total = volume.totalBytes, total > 0, let free = volume.freeBytes else { continue }
            let clamped = max(0, free)
            let fraction = Double(clamped) / Double(total)
            guard fraction < lowSpaceFraction else { continue }
            if let current = fullest, current.fraction <= fraction { continue }
            fullest = (fraction: fraction,
                       alert: WidgetSnapshot.DiskAlert(name: volume.name, freeBytes: clamped, totalBytes: total))
        }
        return (count: volumes.count, alert: fullest?.alert)
    }

    /// Primo istante del mese di `now`.
    public static func monthStart(of now: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .month, for: now)?.start ?? now
    }
}
