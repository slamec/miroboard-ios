# MiroBoard for iPad

A Freeform-style whiteboard with folders, written natively in SwiftUI and PencilKit.

- Apple Pencil ink with Apple's pens, eraser, lasso and ruler (PencilKit)
- Sticky notes, text, shapes and photos; copy, paste and drag in from other apps
- Boards organised in folders, with previews; search and sort
- PDF export, PDF and picture import
- Backups in the same format as MiroBoard on the web, in both directions
- Works fully offline; boards are stored on the device

## Build

```
brew install xcodegen
xcodegen generate
open MiroBoard.xcodeproj
```

Every push is built on GitHub Actions and walked through in the iPad simulator;
the screenshots are attached to each run.
