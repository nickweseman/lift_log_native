import SwiftUI
import XCTest

/// The Watch header, drawn by the iPhone simulator (project.yml compiles the same file into this target).
@MainActor
final class ExerciseHeaderTests: XCTestCase {
    private func draw(_ name: String, width: CGFloat? = nil) throws -> UIImage {
        let renderer = ImageRenderer(content: ExerciseHeader(name: name))
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        let image = try XCTUnwrap(renderer.uiImage)
        let attachment = XCTAttachment(image: image)
        attachment.name = "watch-header-\(name)-\(width.map { "\(Int($0))" } ?? "ideal")"
        attachment.lifetime = .keepAlways
        add(attachment)
        return image
    }

    func testLongMachineIsLeftOutWhole() throws {
        let alone = try draw("Abdominal Noodles")
        let both = try draw("Abdominal Noodles · Matrix Abdominal Crunch", width: alone.size.width + 4)
        XCTAssertEqual(both.pngData(), alone.pngData(), "Only the whole exercise name, at full size")
    }

    func testMachineShrinksBeforeItIsLeftOut() throws {
        let name = "Abdominal Noodles · Matrix"
        let full = try draw(name), alone = try draw("Abdominal Noodles")
        let shrunk = try draw(name, width: full.size.width - 4)
        XCTAssertGreaterThan(shrunk.size.width, alone.size.width)
        XCTAssertLessThan(shrunk.size.width, full.size.width)
        XCTAssertEqual(shrunk.size.height, full.size.height)
    }

    func testShortNameShowsBoth() throws {
        XCTAssertEqual(try draw("Row · Cable", width: 150).pngData(), try draw("Row · Cable").pngData())
        XCTAssertGreaterThan(try draw("Row · Cable").size.width, try draw("Row").size.width)
    }

    func testLongExerciseAloneStaysOnOneLine() throws {
        let long = "Single arm half kneeling overhead cable extension"
        let cut = try draw(long, width: 150)
        XCTAssertLessThanOrEqual(cut.size.width, 150)
        XCTAssertEqual(cut.size.height, try draw("Row").size.height)
        XCTAssertEqual(try draw(long + " · Matrix", width: 150).pngData(), cut.pngData())
    }
}
