import XCTest
@testable import Holoscape

final class SkinLayoutDescriptorTests: XCTestCase {

    func testSkinDefinitionDecodesVesselLayoutBlock() throws {
        let json = """
        {
          "version": "4.0",
          "name": "Vessel Skin",
          "layout": {
            "vesselGap": 24,
            "channelVessel": {
              "dock": "left",
              "size": 248,
              "capStart": 96,
              "capEnd": 56,
              "height": 618,
              "verticalAlign": "top",
              "verticalOffset": 18,
              "variant": "mercuryControlSpine"
            },
            "screenVessel": {
              "viewportInsets": { "top": 12, "right": 14, "bottom": 14, "left": 12 },
              "variant": "mercuryScreenBody"
            },
            "seam": { "thickness": 20, "style": "mechanical" }
          }
        }
        """.data(using: .utf8)!

        let skin = try JSONDecoder().decode(SkinDefinition.self, from: json)
        let layout = try XCTUnwrap(skin.layout)
        let channel = try XCTUnwrap(layout.channelVessel)
        let screen = try XCTUnwrap(layout.screenVessel)
        let seam = try XCTUnwrap(layout.seam)

        XCTAssertEqual(layout.vesselGap, 24)
        XCTAssertEqual(channel.dock, .left)
        XCTAssertEqual(channel.size, 248)
        XCTAssertEqual(channel.capStart, 96)
        XCTAssertEqual(channel.capEnd, 56)
        XCTAssertEqual(channel.height, 618)
        XCTAssertEqual(channel.verticalAlign, .top)
        XCTAssertEqual(channel.verticalOffset, 18)
        XCTAssertEqual(channel.variant, .mercuryControlSpine)
        XCTAssertEqual(screen.viewportInsets, SkinLayoutInsets(top: 12, right: 14, bottom: 14, left: 12))
        XCTAssertEqual(screen.variant, .mercuryScreenBody)
        XCTAssertEqual(seam.thickness, 20)
        XCTAssertEqual(seam.style, .mechanical)
    }

    func testUnsupportedDockDecodesWithoutFailingManifest() throws {
        let json = """
        {
          "layout": {
            "channelVessel": { "dock": "right", "size": 240, "capStart": 64, "capEnd": 40 },
            "screenVessel": {
              "viewportInsets": { "top": 6, "right": 6, "bottom": 6, "left": 6 }
            },
            "seam": { "thickness": 10, "style": "flat" }
          }
        }
        """.data(using: .utf8)!

        let skin = try JSONDecoder().decode(SkinDefinition.self, from: json)
        guard case .unsupported("right") = skin.layout?.channelVessel?.dock else {
            return XCTFail("Unknown dock values must decode as unsupported instead of failing the full manifest")
        }
    }

    func testUnsupportedVariantsDecodeWithoutFailingManifest() throws {
        let json = """
        {
          "layout": {
            "channelVessel": {
              "dock": "left",
              "size": 248,
              "capStart": 96,
              "capEnd": 56,
              "variant": "heroSpine"
            },
            "screenVessel": {
              "viewportInsets": { "top": 12, "right": 14, "bottom": 14, "left": 12 },
              "variant": "heroScreen"
            },
            "seam": { "thickness": 20, "style": "mechanical" }
          }
        }
        """.data(using: .utf8)!

        let skin = try JSONDecoder().decode(SkinDefinition.self, from: json)
        guard case .unsupported("heroSpine") = skin.layout?.channelVessel?.variant else {
            return XCTFail("Unknown channel vessel variants must decode as unsupported")
        }
        guard case .unsupported("heroScreen") = skin.layout?.screenVessel?.variant else {
            return XCTFail("Unknown screen vessel variants must decode as unsupported")
        }
    }

    func testUnsupportedVerticalAlignmentDecodesWithoutFailingManifest() throws {
        let json = """
        {
          "layout": {
            "channelVessel": {
              "dock": "left",
              "size": 248,
              "capStart": 96,
              "capEnd": 56,
              "height": 618,
              "verticalAlign": "baseline"
            },
            "screenVessel": {
              "viewportInsets": { "top": 12, "right": 14, "bottom": 14, "left": 12 }
            },
            "seam": { "thickness": 20, "style": "mechanical" }
          }
        }
        """.data(using: .utf8)!

        let skin = try JSONDecoder().decode(SkinDefinition.self, from: json)
        guard case .unsupported("baseline") = skin.layout?.channelVessel?.verticalAlign else {
            return XCTFail("Unknown channel vessel verticalAlign values must decode as unsupported")
        }
    }

    func testSkinDefinitionDecodesIslandsLayoutBlock() throws {
        let json = """
        {
          "version": "4.0",
          "name": "Islands Skin",
          "layout": {
            "islands": {
              "channels": {
                "rect": { "x": 24, "y": 48, "width": 236, "height": 620 },
                "corner": 14,
                "padding": { "top": 10, "right": 8, "bottom": 10, "left": 8 },
                "backdrop": "blur"
              },
              "screen": {
                "rect": { "x": 284, "y": 48, "width": 692, "height": 500 },
                "corner": 12,
                "path": [
                  {
                    "points": [
                      { "x": 284, "y": 48 },
                      { "x": 976, "y": 48 },
                      { "x": 976, "y": 548 },
                      { "x": 284, "y": 548 }
                    ]
                  }
                ]
              },
              "composer": {
                "rect": { "x": 284, "y": 564, "width": 692, "height": 112 },
                "corner": 18
              },
              "tabs": {
                "rect": { "x": 284, "y": 16, "width": 692, "height": 28 },
                "backdrop": "acrylic"
              }
            }
          }
        }
        """.data(using: .utf8)!

        let skin = try JSONDecoder().decode(SkinDefinition.self, from: json)
        let islands = try XCTUnwrap(skin.layout?.islands)

        XCTAssertEqual(islands.channels.rect, SkinRect(x: 24, y: 48, width: 236, height: 620))
        XCTAssertEqual(islands.channels.corner, 14)
        XCTAssertEqual(islands.channels.padding, SkinLayoutInsets(top: 10, right: 8, bottom: 10, left: 8))
        XCTAssertEqual(islands.channels.backdrop, .blur)
        XCTAssertEqual(islands.screen.rect, SkinRect(x: 284, y: 48, width: 692, height: 500))
        XCTAssertEqual(islands.screen.path?.count, 1)
        XCTAssertEqual(islands.composer?.rect.height, 112)
        XCTAssertEqual(islands.tabs?.rect.width, 692)
        guard case .unsupported("acrylic") = islands.tabs?.backdrop else {
            return XCTFail("Unknown island backdrop values must decode as unsupported instead of failing manifest decode")
        }
    }
}
