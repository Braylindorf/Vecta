import SwiftUI
import VectaUI

@main
struct VectaApplication: App {
    @NSApplicationDelegateAdaptor(VectaAppDelegate.self) private var delegate
    var body: some Scene { VectaScenes() }
}
