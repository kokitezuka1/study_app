import Foundation

/// Duet・秘書の命令を、動きの記録に残す（命令の名前と、触ったノート・ページだけ。渡された文は残さない）。
@MainActor
enum SecretaryActivity {
    static func record(_ definition: SecretaryActionDefinition, _ args: SecretaryObject, at now: Date,
                       registry: SecretaryActionRegistry, log: ActivityLog?) {
        guard let log else { return }
        for entry in entries(definition, args, at: now, registry: registry) { log.add(entry) }
    }

    static func entries(_ definition: SecretaryActionDefinition, _ args: SecretaryObject, at now: Date,
                        registry: SecretaryActionRegistry) -> [ActivityEntry] {
        // まとめて実行は、中の手順ごとに残す（同じ所の同じ命令は、記録の側で1行にまとまる）。
        if definition.name == SecretaryBatchAction.name {
            return (args["steps"]?.array ?? []).flatMap { step -> [ActivityEntry] in
                guard let inner = registry.definition(step["action"]?.string ?? ""), !inner.readOnly else { return [] }
                return entries(inner, step["args"]?.object ?? [:], at: now, registry: registry)
            }
        }
        let page = args["page"]
        let id = page?.string ?? ""
        // ページは id でも番号でも渡せる。
        let number = page?.number.map { Int($0) } ?? Int(id) ?? 0
        return [ActivityEntry(start: now, author: .duet, note: args["note"]?.string ?? "", page: number > 0 ? "" : id,
                              number: number, counts: [.command: 1], detail: definition.confirmTitle ?? definition.name)]
    }
}
