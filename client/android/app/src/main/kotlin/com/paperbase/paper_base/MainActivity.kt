package com.paperbase.paper_base

import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    // Going back from the first page leaves the app as it is, like the home key.
    override fun popSystemNavigator(): Boolean = moveTaskToBack(true)
}
