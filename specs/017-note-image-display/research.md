# Implementation decisions

## Size the inline image from its aspect ratio

A width-based reservation keeps image text legible inline and moves the next paragraph below tall photos. A fixed box with aspect fit shows the edges but makes screenshots small. Using the editor’s actual content width for both sizing and placement avoids mismatches during window resize. Keep the existing minimum footprint for unavailable assets and a 44-point target for unusually short previews.

## Present the existing viewer as a full-screen cover

The item-driven cover takes over the current viewport while preserving the original note. Keep the native toolbar and explicit Done and Share. Fit the image in the content safe area at opening. SwiftUI’s cover is available before the deployment target. Apple’s modality guidance identifies fullscreen presentation as a fit for photo viewing. [SwiftUI fullScreenCover](https://developer.apple.com/documentation/swiftui/view/fullscreencover(item:ondismiss:content:)) · [Apple HIG Modality](https://developer.apple.com/design/human-interface-guidelines/modality)
