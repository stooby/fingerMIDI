//
//  fingerMIDI.swift
//  fingerMIDI
//
//  Created by Scott Tooby on 5/22/26.
//

import SwiftUI

@main
struct fingerMIDIApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        // Make the window honor ContentView's .frame limits: fixed pt height and a
        // minimum width that can grow but not shrink. .contentSize (not .contentMinSize)
        // is required so the max-height constraint pins the height instead of only setting a floor.
        .windowResizability(.contentSize)
    }
}
