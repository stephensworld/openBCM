// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

@main
struct OpenBCMApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}
