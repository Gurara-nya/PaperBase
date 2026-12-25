# Changelog

## Changed for PaperBase, since 2026-12-24

This is a copy of prism_ui 0.2.0 (https://pub.dev/packages/prism_ui) that has
been changed for use in PaperBase. It is not the original.

- Glass can be ground: `LiquidGlassStyle.frosted`, and `PrismApp.liquidGlassFrost`, which grinds every pane and can be animated (`app.dart`, `liquid_glass.dart`, `liquid_glass_capture.dart`).
- Menus and alerts are thinner and banners are ground a little (`liquid_glass.dart`).
- Turning the glass on or off cross-fades the screen, as a change of theme does (`app.dart`, `theme_cross_fade.dart`).
- With glass, the shade under a page's bar leans: dense under the title, thin under the buttons (`scaffold.dart`, `sheet_header.dart`).
- A stacked banner fades in as it drops (`banner.dart`).
- A button switched off by its own press lets go of the press in a fade and no longer trips an assertion (`press_surface.dart`, `common_button.dart`).
- A list that gets shorter than where it stands glides back to its end (`scroll_behavior.dart`).
- `InputDialog.autofocus`; a text the dialog refuses keeps the focus, and its left button fades from Cancel to Reset (`input.dart`).
- A tooltip takes longer to fade out (`tooltip.dart`).
- `SegmentedControl.track` puts the control on a surface of the caller's, and a control squeezed to nothing no longer throws (`segmented_control.dart`).
- Text grows and shrinks to a new `textScale` on a spring (`app.dart`).
- A field's placeholder and a search field's clear button fade instead of coming and going at once, and the line that says what is wrong with a text opens and closes under the field (`text_field.dart`, `search_field.dart`).
- What is docked at the foot of a sheet's content keeps its distance from the keyboard; its last few pixels were covered before (`snap_sheet.dart`).
- `BarredNavigator` marks a navigator that lies under a bar of the app. Sheets and menus opened from its pages go over that bar, on the navigator above, which `overlayNavigatorOf` finds (`sheet_navigator.dart`, `sheet.dart`, `snap_sheet.dart`, `popup.dart`).
- The thumb of a slider glides to a new value, the bubble over it to the width of a new text, and the thumb uncovers ticks bit by bit as it goes by (`slider.dart`).
- `controlSingleActivator` goes by `defaultTargetPlatform`, as the rest of the kit does (`keyboard.dart`).

## 0.2.0

- **Breaking changes** include the removal of `KeyedAnimatedList` and changes to button models. The package no longer depends on Freezed.
- Add pull-to-refresh with `RefreshScrollView` and `SliverRefresh`. The refresh indicator stays visible until the task completes.
- Add `ConnectedButtonGroup` for related actions and `ProportionBar` for showing parts of a whole.
- Improve grouped list spacing, keyboard focus, sheet dismissal and popup transitions. Fix a liquid glass shader buffer limit on Metal.

## 0.1.3

- Section headers take a caption under their title; success and warning fills get a content color; an alert route grows from a point it chooses; body text emphasizes a span without restating its size or color; a menu row names its widest label.
- Lists keep a row's title beside a long trailing value, keep their end in place only where asked, and keep feeds out of the frames bar items fade in. Reversed page and sheet lists open at their top, and a nested sheet closes when its first page pops.
- A press the tap drops after winning fades, a floating sheet foot is rounded where the display reports no corners, and the selection owner keeps or closes the edit menu.

## 0.1.2

`OpenContainer` takes a `transition`, push by default or zoom.

## 0.1.1

Install from pub.dev in the README.

## 0.1.0

First release. No native code: read system colors in the app and pass them in as seeds.
