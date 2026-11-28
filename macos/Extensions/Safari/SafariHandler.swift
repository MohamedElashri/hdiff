import Foundation
import SafariServices

@objc(HDiffSafariHandler)
final class SafariHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let reply = NSExtensionItem()
        do {
            guard let message = (context.inputItems.first as? NSExtensionItem)?
                .userInfo?[SFExtensionMessageKey] as? [String: String],
                  let type = message["type"], let content = message["content"], !content.isEmpty else {
                throw IntakeFailure("Safari did not provide anything to compare.")
            }
            let name: String
            switch type {
            case "page": name = "Page.html"
            case "element": name = "Element.html"
            case "style": name = "Computed Styles.css"
            case "console": name = "JavaScript Result.json"
            case "selection": name = "Selection.txt"
            default: throw IntakeFailure("Unsupported Safari capture.")
            }
            guard let inbox = SharedInbox() else { throw IntakeFailure("The hdiff shared container is unavailable.") }
            try inbox.enqueue([.data(name, Data(content.utf8))], label: message["label"])
            DistributedNotificationCenter.default().post(name: SharedInbox.changed, object: nil)
            reply.userInfo = [SFExtensionMessageKey: ["ok": true]]
            if let url = URL(string: "hdiff://inbox") {
                context.open(url) { _ in context.completeRequest(returningItems: [reply]) }
                return
            }
        } catch {
            reply.userInfo = [SFExtensionMessageKey: ["ok": false, "error": error.localizedDescription]]
        }
        context.completeRequest(returningItems: [reply])
    }
}
