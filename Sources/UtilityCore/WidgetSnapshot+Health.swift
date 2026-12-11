import Foundation

// Da un'analisi completa al riassunto per il widget. File separato da WidgetSnapshot.swift perché
// quello è compilato anche dentro il widget, che non conosce HealthSnapshot né HealthScore.

public extension WidgetSnapshot {
    /// Il riassunto di un'analisi completa. `lastBackup` è la data dell'ultimo backup di Time Machine
    /// (dal report): si tiene solo se il backup risulta configurato.
    init(health: HealthSnapshot, lastBackup: Date?) {
        self.init(date: health.date,
                  score: health.score,
                  label: HealthScore.level(for: health.score).label,
                  freeBytes: health.diskFree,
                  totalBytes: health.diskTotal,
                  lastBackupDate: health.backupConfigured == true ? lastBackup : nil,
                  backupConfigured: health.backupConfigured)
    }
}
