package com.example.smart_chat

import android.content.Intent
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "agent/phone").setMethodCallHandler { call, result ->
            val service = AgentService.instance
            if (service != null) {
                service.run(call.method, call.arguments as? Map<*, *>) { result.success(it) }
            } else {
                if (call.method != "start" && call.method != "done")
                    startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                result.success("خدمة التحكم مقفولة. المستخدم لازم يفعّلها من إعدادات إمكانية الوصول.")
            }
        }
    }
}
