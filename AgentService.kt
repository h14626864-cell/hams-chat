package com.example.smart_chat

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.graphics.Bitmap
import android.os.Build
import android.util.Base64
import android.view.Display
import java.io.ByteArrayOutputStream
import android.graphics.Color
import android.graphics.PixelFormat
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

class AgentService : AccessibilityService() {
    companion object { var instance: AgentService? = null }

    private val blocked = Regex("bank|wallet|pay|instapay|cash|fawry|cib|nbe|authenticator|password|packageinstaller|com\\.android\\.settings", RegexOption.IGNORE_CASE)
    private val risky = Regex("send|pay|buy|order|delete|remove|confirm|transfer|submit|post|share|call|install|allow|إرسال|ارسال|أرسل|دفع|ادفع|شراء|اشتري|طلب|حذف|مسح|تأكيد|تاكيد|تحويل|نشر|مشاركة|اتصال|تثبيت|سماح", RegexOption.IGNORE_CASE)
    private var nodes = listOf<AccessibilityNodeInfo>()
    private var bar: LinearLayout? = null
    private var stopped = false
    private var pending: ((String) -> Unit)? = null
    private val handler = Handler(Looper.getMainLooper())

    override fun onServiceConnected() { instance = this }
    override fun onDestroy() { hide(); instance = null; super.onDestroy() }
    override fun onAccessibilityEvent(e: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    fun run(action: String, args: Map<*, *>?, done: (String) -> Unit) {
        if (action == "start") { stopped = false; return done("") }
        if (action == "done") { hide(); return done("") }
        if (stopped) return done("STOP")
        show("المساعد بيتحكم في الموبايل", null)
        val later = { text: String -> handler.postDelayed({ done(if (stopped) "STOP" else text) }, 1200); Unit }
        val arg = args?.values?.firstOrNull()?.toString() ?: ""
        if (action == "open_app") return later(open(arg))
        if (action == "press") {
            performGlobalAction(if (arg == "home") GLOBAL_ACTION_HOME else GLOBAL_ACTION_BACK)
            return later("تم")
        }
        val root = rootInActiveWindow ?: return later("مش قادر أقرا الشاشة")
        val app = root.packageName?.toString() ?: ""
        if (blocked.containsMatchIn(app)) return later("التطبيق ده محمي، ممنوع قراءته أو التحكم فيه")
        when (action) {
            "read_screen" -> later(read(root))
            "screenshot" -> {
                if (Build.VERSION.SDK_INT < 30) return later("الرؤية محتاجة أندرويد 11")
                takeScreenshot(Display.DEFAULT_DISPLAY, mainExecutor, object : TakeScreenshotCallback {
                    override fun onSuccess(s: ScreenshotResult) {
                        val image = Bitmap.wrapHardwareBuffer(s.hardwareBuffer, s.colorSpace)
                            ?.copy(Bitmap.Config.ARGB_8888, false)
                        s.hardwareBuffer.close()
                        val out = ByteArrayOutputStream()
                        image?.compress(Bitmap.CompressFormat.JPEG, 60, out)
                        done(Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP))
                    }
                    override fun onFailure(code: Int) = done("")
                })
            }
            "scroll" -> {
                val target = all(root).firstOrNull { it.isScrollable }
                target?.performAction(if (arg == "up") AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD else AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
                later(if (target == null) "مفيش تمرير" else "تم")
            }
            "tap", "type_text" -> {
                val node = nodes.getOrNull(args?.get("index")?.toString()?.toIntOrNull() ?: -1)
                if (node == null || !node.refresh()) return later("العنصر اتغير، اقرا الشاشة تاني")
                if (action == "type_text") {
                    if (node.isPassword) return later("ممنوع الكتابة في خانة باسورد")
                    val b = Bundle()
                    b.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, args?.get("text")?.toString())
                    node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, b)
                    return later("تم")
                }
                var target: AccessibilityNodeInfo? = node
                while (target != null && !target.isClickable) target = target.parent
                val button = target ?: return later("العنصر مش بيتداس")
                val label = all(button).joinToString(" ") { label(it) }.trim()
                val click = {
                    button.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                    later("تم")
                }
                if (label.isNotEmpty() && !risky.containsMatchIn(label)) return click()
                pending = done
                show("أدوس على «${label.ifEmpty { "زرار من غير اسم" }}»؟") { yes ->
                    pending = null
                    show("المساعد بيتحكم في الموبايل", null)
                    if (yes && rootInActiveWindow?.packageName?.toString() == app && button.refresh()) click()
                    else later("المستخدم رفض أو الشاشة اتغيرت")
                }
            }
            else -> later("أداة غير معروفة")
        }
    }

    private fun label(n: AccessibilityNodeInfo) = "${n.text ?: ""} ${n.contentDescription ?: ""}".trim()

    private fun all(n: AccessibilityNodeInfo): List<AccessibilityNodeInfo> =
        listOf(n) + (0 until n.childCount).mapNotNull { n.getChild(it) }.flatMap { all(it) }

    private fun read(root: AccessibilityNodeInfo): String {
        nodes = all(root).filter { it.isVisibleToUser && !it.isPassword && (it.isClickable || it.isEditable || label(it).isNotEmpty()) }.take(120)
        return nodes.mapIndexed { i, n ->
            "$i: ${label(n).take(80)}${if (n.isClickable) " [زرار]" else ""}${if (n.isEditable) " [كتابة]" else ""}"
        }.joinToString("\n")
    }

    private fun open(name: String): String {
        val main = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val app = packageManager.queryIntentActivities(main, 0)
            .firstOrNull { it.loadLabel(packageManager).toString().contains(name, true) }
            ?: return "التطبيق مش موجود"
        val id = app.activityInfo.packageName
        if (blocked.containsMatchIn(id)) return "التطبيق ده محمي"
        startActivity(packageManager.getLaunchIntentForPackage(id))
        return "اتفتح"
    }

    private fun show(text: String, answer: ((Boolean) -> Unit)?) {
        hide()
        val box = LinearLayout(this)
        box.orientation = LinearLayout.VERTICAL
        box.setBackgroundColor(Color.rgb(30, 30, 60))
        box.setPadding(24, 16, 24, 16)
        box.addView(TextView(this).apply { this.text = text; setTextColor(Color.WHITE) })
        fun button(title: String, f: () -> Unit) =
            box.addView(Button(this).apply { this.text = title; setOnClickListener { f() } })
        if (answer != null) {
            button("وافق") { answer(true) }
            button("ارفض") { answer(false) }
        }
        button("إيقاف") {
            stopped = true
            hide()
            pending?.invoke("STOP")
            pending = null
        }
        getSystemService(WindowManager::class.java).addView(box, WindowManager.LayoutParams(
            -2, -2, WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE, PixelFormat.TRANSLUCENT
        ).apply { gravity = Gravity.TOP or Gravity.END })
        bar = box
    }

    private fun hide() {
        bar?.let { getSystemService(WindowManager::class.java).removeView(it) }
        bar = null
    }
}
