package com.gt7.overclock

import android.annotation.SuppressLint
import android.app.Activity
import android.os.Bundle
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.webkit.WebViewClient
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.json.JSONObject

class MainActivity : Activity() {
    private lateinit var web: WebView
    private val worker = Executors.newSingleThreadExecutor()
    private val moduleDir = "/data/adb/modules/realme_gt7_overclock_yierbubu"

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        web = WebView(this)
        web.setBackgroundColor(android.graphics.Color.rgb(255, 245, 239))
        web.settings.javaScriptEnabled = true
        web.settings.domStorageEnabled = false
        web.settings.allowFileAccess = true
        web.settings.allowContentAccess = false
        web.settings.setSupportZoom(false)
        web.webViewClient = WebViewClient()
        web.webChromeClient = WebChromeClient()
        web.addJavascriptInterface(RootBridge(), "ksu")
        setContentView(web)
        web.loadUrl("file:///android_asset/webroot/index.html")
    }

    inner class RootBridge {
        @JavascriptInterface
        fun exec(command: String, @Suppress("UNUSED_PARAMETER") params: String, callbackId: String) {
            // Match the WebUI's narrow command vocabulary. Never accept arbitrary shell text.
            val allowed = Regex("^(status|pause|resume|ltpo-status|ltpo-enable|ltpo-disable|set 1280x2800-(60|90|120|144|165))$")
            if (!allowed.matches(command) || !callbackId.matches(Regex("^gt7t9_[0-9]+_[0-9]+$"))) {
                callback(callbackId, 2, "", "无效操作")
                return
            }
            worker.execute {
                var rc = 1
                var out = ""
                var err = ""
                try {
                    val script = "test -x '$moduleDir/control.sh' || { echo '未找到已安装的 GT7 KernelSU 模块'; exit 20; }; sh '$moduleDir/control.sh' $command"
                    val process = ProcessBuilder("su", "-c", script).start()
                    val stdout = ByteArrayOutputStream()
                    val stderr = ByteArrayOutputStream()
                    val outThread = Thread { process.inputStream.use { it.copyTo(stdout) } }
                    val errThread = Thread { process.errorStream.use { it.copyTo(stderr) } }
                    outThread.start(); errThread.start()
                    if (!process.waitFor(28, TimeUnit.SECONDS)) {
                        process.destroyForcibly()
                        throw IllegalStateException("Root 命令执行超时")
                    }
                    outThread.join(1000); errThread.join(1000)
                    rc = process.exitValue()
                    out = stdout.toString("UTF-8").take(12000)
                    err = stderr.toString("UTF-8").take(4000)
                } catch (e: Exception) {
                    err = e.message ?: "Root 执行失败"
                }
                callback(callbackId, rc, out, err)
            }
        }
    }

    private fun callback(id: String, rc: Int, out: String, err: String) {
        if (!id.matches(Regex("^gt7t9_[0-9]+_[0-9]+$"))) return
        runOnUiThread {
            val js = "if(window[${
                JSONObject.quote(id)
            }]) window[${
                JSONObject.quote(id)
            }]($rc,${JSONObject.quote(out)},${JSONObject.quote(err)});"
            web.evaluateJavascript(js, null)
        }
    }

    override fun onDestroy() {
        worker.shutdownNow()
        web.destroy()
        super.onDestroy()
    }
}
