import ApplicationServices
import Testing

@testable import Hands

/// An accessibility tree that is not an app, for the rule that names an element from inside.
private struct Named: NameNode {
    var role: String
    var title: String?
    var value: String?
    var listed = false
    var answers = true
    var children: [Named] = []

    var namingFacts: NamingFacts? {
        answers ? NamingFacts(role: role, ownName: title, isListed: listed) : nil
    }

    var staticText: String? { value }
    func walkedChildren(role: String) -> [Named] { children }

    static func text(_ value: String) -> Named { Named(role: kAXStaticTextRole, value: value) }
}

@Suite struct NameInsideTests {
    @Test func aTextAreaHoldingALinkStaysNamelessAsTheWalkLeavesIt() {
        // FLY-35: TextEdit's text area with one link inside. The walk never looks into a text
        // area, so the read made before a click must not name it after the link either.
        let link = Named(role: "AXLink", listed: true, children: [.text("Open the settings")])
        let area = Named(role: kAXTextAreaRole, children: [link])
        #expect(AXWalker.nameInside(of: area, role: kAXTextAreaRole) == .nothing)
    }

    @Test func aNamelessControlTakesTheFirstTextInside() {
        let row = Named(role: kAXRowRole, children: [Named(role: kAXCellRole, children: [.text("General")])])
        #expect(AXWalker.nameInside(of: row, role: kAXRowRole) == .found("General"))
        let button = Named(role: kAXButtonRole, children: [Named(role: kAXImageRole, title: "Share")])
        #expect(AXWalker.nameInside(of: button, role: kAXButtonRole) == .found("Share"))
    }

    @Test func anElementWithALineOfItsOwnNamesItselfNotWhatHoldsIt() {
        let row = Named(role: kAXRowRole, children: [
            Named(role: kAXButtonRole, title: "Info", listed: true),
            Named(role: kAXCheckBoxRole, listed: true, children: [.text("Inside the checkbox")]),
            .text("Wi-Fi"),
        ])
        #expect(AXWalker.nameInside(of: row, role: kAXRowRole) == .found("Wi-Fi"))
    }

    @Test func nothingIsLookedForInsideAMenuItemOrALeaf() {
        let inside = [Named.text("hidden")]
        #expect(AXWalker.nameInside(of: Named(role: kAXMenuItemRole, children: inside), role: kAXMenuItemRole) == .nothing)
        let group = Named(role: kAXGroupRole, children: [Named(role: kAXTextFieldRole, children: inside)])
        #expect(AXWalker.nameInside(of: group, role: kAXGroupRole) == .nothing)
    }

    @Test func anInsideThatCouldNotBeReadToItsEndIsUnsure() {
        var silent = Named.text("late")
        silent.answers = false
        #expect(AXWalker.nameInside(of: Named(role: kAXButtonRole, children: [silent]), role: kAXButtonRole) == .unsure)

        let crowd = Array(repeating: Named(role: kAXGroupRole), count: AXWalker.insideNameLimit) + [.text("too far")]
        #expect(AXWalker.nameInside(of: Named(role: kAXButtonRole, children: crowd), role: kAXButtonRole) == .unsure)
    }
}
