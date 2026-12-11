// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A private pasteboard item: dragging a cell never hands an app id to another app as a URL. The
/// model already knows what is being dragged (`draggingID`); the token only makes the drag a
/// real AppKit drag and is ignored by every other app.
enum LaunchpadDragPayload {
    static let prefix = "altspace-launchpad:"
    static let types: [UTType] = [.utf8PlainText, .plainText]

    static func provider(for cellID: String) -> NSItemProvider {
        NSItemProvider(object: (prefix + cellID) as NSString)
    }
}

/// Each grid cell: live insertion bar / folder ring while hovered, the drop itself on release.
struct LaunchpadCellDropDelegate: DropDelegate {
    let model: LaunchpadModel
    let cell: LaunchpadCell

    func validateDrop(info: DropInfo) -> Bool { model.isDragging }
    func dropEntered(info: DropInfo) { model.dragEntered(cell) }
    func dropExited(info: DropInfo) { model.dragExited(cell) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        model.dragUpdated(cell)
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool { model.performDrop(on: cell) }
}

/// The empty part of a page (or of the open folder): append to that page / folder.
struct LaunchpadPageDropDelegate: DropDelegate {
    let model: LaunchpadModel
    let page: Int

    func validateDrop(info: DropInfo) -> Bool { model.isDragging }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { model.performDrop(onPage: page) }
}

/// The page edges: hold to turn the page.
struct LaunchpadEdgeDropDelegate: DropDelegate {
    let model: LaunchpadModel
    let direction: Int

    func validateDrop(info: DropInfo) -> Bool { model.isDragging }
    func dropEntered(info: DropInfo) { model.dragEnteredEdge(direction) }
    func dropExited(info: DropInfo) { model.dragExitedEdge(direction) }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { model.performDrop(onPage: model.page) }
}

/// Around an open folder and on the backdrop: hold to close the folder, release to take the app
/// out of it (or, with no folder open, to put it at the end of the current page).
struct LaunchpadOutsideDropDelegate: DropDelegate {
    let model: LaunchpadModel

    func validateDrop(info: DropInfo) -> Bool { model.isDragging }
    func dropEntered(info: DropInfo) { model.dragEnteredOutsideFolder() }
    func dropExited(info: DropInfo) { model.dragExitedOutsideFolder() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { model.performDropOutside() }
}

/// A section header in My Groups: release to move the app into that group (or out of every
/// group, on "Ungrouped").
struct LaunchpadSectionDropDelegate: DropDelegate {
    let model: LaunchpadModel
    let sectionID: String

    func validateDrop(info: DropInfo) -> Bool { model.isDragging }
    func dropEntered(info: DropInfo) { model.dragEntered(section: sectionID) }
    func dropExited(info: DropInfo) { model.dragExited(section: sectionID) }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { model.performDrop(onSection: sectionID) }
}
