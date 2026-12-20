package __PKG__

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val engine = GlEngine(flutterEngine.renderer)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "masking_editor/engine")
            .setMethodCallHandler(engine)
    }
}
