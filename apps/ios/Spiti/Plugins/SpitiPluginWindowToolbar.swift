import Combine
import Foundation
import SpitiPluginKit
import SwiftUI

/// Host-scoped window toolbar item wrapper ensuring globally unique IDs across plugins.
struct HostWindowToolbarItem: Identifiable {
    let id: PluginScopedID
    let pluginID: String
    let item: PluginWindowToolbarItem
}

#if targetEnvironment(macCatalyst)
/// Isolated leaf modifier subscribing to `SpitiPluginHost.windowToolbarItemsSubject` (non-`@Published`)
/// so plugin toolbar updates never re-render `WorkspaceSplitView` or editors.
struct MacPluginWindowToolbarModifier: ViewModifier {
    let pluginHost: SpitiPluginHost?

    @State private var items: [HostWindowToolbarItem] = []

    func body(content: Content) -> some View {
        content
            .toolbar {
                ForEach(items) { hostItem in
                    ToolbarItem(placement: .topBarTrailing) {
                        hostItem.item.content
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
            .onReceive(publisher) { next in
                items = next
            }
            .task(id: pluginHost.map(ObjectIdentifier.init)) {
                guard let pluginHost else {
                    items = []
                    return
                }
                pluginHost.acquireWindowToolbarObserver()
                defer { pluginHost.releaseWindowToolbarObserver() }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3600))
                }
            }
    }

    private var publisher: AnyPublisher<[HostWindowToolbarItem], Never> {
        if let pluginHost {
            return pluginHost.windowToolbarItemsSubject.eraseToAnyPublisher()
        }
        return Just([]).eraseToAnyPublisher()
    }
}
#endif

extension SpitiPluginHost {
    func acquireWindowToolbarObserver() {
        guard !isHostShutDown else { return }
        mountedWindowToolbarObserverCount += 1
        syncWindowToolbarLifecycle()
    }

    func releaseWindowToolbarObserver() {
        mountedWindowToolbarObserverCount = max(0, mountedWindowToolbarObserverCount - 1)
        syncWindowToolbarLifecycle()
    }

    func makeWindowToolbarSink(for pluginID: String) -> PluginWindowToolbarSink {
        PluginWindowToolbarSink { [weak self] items in
            guard let self, !self.isHostShutDown else { return }
            let scoped = items.map { item in
                HostWindowToolbarItem(
                    id: PluginScopedID(pluginID: pluginID, id: item.id),
                    pluginID: pluginID,
                    item: item
                )
            }
            if scoped.isEmpty {
                self.windowToolbarItemsByPlugin.removeValue(forKey: pluginID)
            } else {
                self.windowToolbarItemsByPlugin[pluginID] = scoped
            }
            self.publishMergedWindowToolbarItems()
        }
    }

    func publishMergedWindowToolbarItems() {
        var merged: [HostWindowToolbarItem] = []
        for plugin in registeredUIPlugins {
            if let slice = windowToolbarItemsByPlugin[plugin.pluginID] {
                merged.append(contentsOf: slice)
            }
        }
        windowToolbarItemsSubject.send(merged)
    }

    func syncWindowToolbarLifecycle() {
        let shouldBeActive = isWindowToolbarEnabled && !isHostShutDown && hasAttachedStore && mountedWindowToolbarObserverCount > 0
        for plugin in registeredUIPlugins {
            guard let provider = plugin as? any PluginWindowToolbarProviding else { continue }
            let pluginID = plugin.pluginID
            let wasActive = activeWindowToolbarPluginIDs.contains(pluginID)
            let sink = makeWindowToolbarSink(for: pluginID)
            if shouldBeActive, !wasActive {
                activeWindowToolbarPluginIDs.insert(pluginID)
                provider.onWindowToolbarLifecycleChanged(active: true, context: self, sink: sink)
            } else if !shouldBeActive, wasActive {
                activeWindowToolbarPluginIDs.remove(pluginID)
                provider.onWindowToolbarLifecycleChanged(active: false, context: self, sink: sink)
                windowToolbarItemsByPlugin.removeValue(forKey: pluginID)
            }
        }
        if !shouldBeActive, !windowToolbarItemsSubject.value.isEmpty {
            windowToolbarItemsSubject.send([])
        }
    }
}
