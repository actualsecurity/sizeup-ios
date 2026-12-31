import SizeUpKit
import SwiftUI

/// The Map page's map. (A stub: the drawing comes in the next commit.)
struct MapView: View {
    let content: AreaMap
    var hydrants: [Hydrant] = []
    var nearest: Hydrant.ID? = nil
    var layers: [MapLayers.Mark] = []
    var closures: [MapClosure] = []
    var frame: MapFrame? = nil
    var showsUser = false
    var name: LocalizedStringResource = "Map"
    var covered = EdgeInsets()
    var onPick: (MapPick?) -> Void = { _ in }
    var onMoved: () -> Void = {}

    var body: some View { Color.secondary.opacity(0.2).accessibilityLabel(Text(name)) }
}
