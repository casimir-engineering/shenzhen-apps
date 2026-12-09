package com.shenzhen3d.viewer

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Message
import android.view.View
import android.webkit.ConsoleMessage
import android.webkit.GeolocationPermissions
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.MimeTypeMap
import android.webkit.PermissionRequest
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebView

/**
 * The page's file choices (`<input type=file>`: Open, the Friends picture) go to SZ Files' picker when SZ Files is
 * installed, and to the system's picker (wry's own chooser) when it is not, or when the page asks for the camera.
 * The page gets the same answer either way: content URIs, several when it allows several, of the types it accepts.
 *
 * wry sets its chrome client after MainActivity.onWebViewCreate, so [install] wraps it one turn of the main loop
 * later; everything else the WebView asks goes on to wry's client unchanged.
 */
class SzFilesChooser private constructor(
  private val activity: WryActivity,
  private val inner: WebChromeClient,
) : WebChromeClient() {

  companion object {
    private const val SZ_FILES = "com.intuition.szfiles"
    private const val BASE = "com.shenzhen3d.viewer"

    fun install(activity: WryActivity, webView: WebView) {
      // WebView.getWebChromeClient is API 26; SZ Files itself needs Android 10.
      if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
      webView.post {
        val inner = webView.webChromeClient ?: return@post
        if (inner !is SzFilesChooser) webView.webChromeClient = SzFilesChooser(activity, inner)
      }
    }

    /** SZ Files beside this build: a test build (com.shenzhen3d.viewer.<suffix>) pairs with SZ Files' of the same suffix. */
    private fun szFilesPackage(activity: Activity): String {
      val suffix = activity.packageName.removePrefix(BASE).removePrefix(".")
      return if (suffix.isEmpty()) SZ_FILES else "$SZ_FILES.$suffix"
    }
  }

  override fun onShowFileChooser(
    webView: WebView,
    filePathCallback: ValueCallback<Array<Uri?>?>,
    fileChooserParams: FileChooserParams,
  ): Boolean {
    if (fileChooserParams.isCaptureEnabled) return inner.onShowFileChooser(webView, filePathCallback, fileChooserParams)
    val intent = pickIntent(fileChooserParams) ?: return inner.onShowFileChooser(webView, filePathCallback, fileChooserParams)
    try {
      activity.launchActivityForResult(intent) { result ->
        val data = result?.data
        val uris: Array<Uri?>? = if (result?.resultCode == Activity.RESULT_OK && data?.clipData != null) {
          val clip = data.clipData!!
          Array(clip.itemCount) { clip.getItemAt(it).uri }
        } else {
          FileChooserParams.parseResult(result?.resultCode ?: Activity.RESULT_CANCELED, data)
        }
        filePathCallback.onReceiveValue(uris)
      }
    } catch (e: ActivityNotFoundException) {
      return inner.onShowFileChooser(webView, filePathCallback, fileChooserParams)
    }
    return true
  }

  /** The system picker's intent for these params, sent to SZ Files instead; null when SZ Files can't take it. */
  private fun pickIntent(params: FileChooserParams): Intent? {
    val pkg = szFilesPackage(activity)
    val intent = params.createIntent()
    if (params.mode == FileChooserParams.MODE_OPEN_MULTIPLE) intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
    val accept = params.acceptTypes.map { it.trim() }.filter { it.isNotEmpty() }
    val types = accept.mapNotNull { type ->
      if (type.startsWith(".")) MimeTypeMap.getSingleton().getMimeTypeFromExtension(type.substring(1).lowercase()) else type
    }.distinct()
    if (types.isNotEmpty()) {
      intent.type = if (types.size == 1) types[0] else "*/*"
      if (types.size > 1) intent.putExtra(Intent.EXTRA_MIME_TYPES, types.toTypedArray())
    } else if (accept.isNotEmpty()) {
      // Only extensions Android has no type for: let SZ Files show everything rather than nothing.
      intent.type = "*/*"
    }
    intent.setPackage(pkg)
    val found = try {
      intent.resolveActivity(activity.packageManager)
    } catch (e: Exception) {
      null
    }
    return if (found?.packageName == pkg) intent else null
  }

  // Everything else: wry's client.
  override fun onShowCustomView(view: View, callback: CustomViewCallback) = inner.onShowCustomView(view, callback)
  override fun onHideCustomView() = inner.onHideCustomView()
  override fun onPermissionRequest(request: PermissionRequest) = inner.onPermissionRequest(request)
  override fun onPermissionRequestCanceled(request: PermissionRequest) = inner.onPermissionRequestCanceled(request)
  override fun getDefaultVideoPoster(): Bitmap? = inner.defaultVideoPoster
  override fun getVideoLoadingProgressView(): View? = inner.videoLoadingProgressView
  override fun onJsAlert(view: WebView, url: String, message: String, result: JsResult): Boolean =
    inner.onJsAlert(view, url, message, result)
  override fun onJsConfirm(view: WebView, url: String, message: String, result: JsResult): Boolean =
    inner.onJsConfirm(view, url, message, result)
  override fun onJsPrompt(view: WebView, url: String, message: String, defaultValue: String?, result: JsPromptResult): Boolean =
    inner.onJsPrompt(view, url, message, defaultValue, result)
  override fun onJsBeforeUnload(view: WebView, url: String, message: String, result: JsResult): Boolean =
    inner.onJsBeforeUnload(view, url, message, result)
  override fun onGeolocationPermissionsShowPrompt(origin: String, callback: GeolocationPermissions.Callback) =
    inner.onGeolocationPermissionsShowPrompt(origin, callback)
  override fun onGeolocationPermissionsHidePrompt() = inner.onGeolocationPermissionsHidePrompt()
  override fun onConsoleMessage(consoleMessage: ConsoleMessage): Boolean = inner.onConsoleMessage(consoleMessage)
  override fun onProgressChanged(view: WebView, newProgress: Int) = inner.onProgressChanged(view, newProgress)
  override fun onReceivedTitle(view: WebView, title: String?) = inner.onReceivedTitle(view, title)
  override fun onReceivedIcon(view: WebView, icon: Bitmap?) = inner.onReceivedIcon(view, icon)
  override fun onCreateWindow(view: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message?): Boolean =
    inner.onCreateWindow(view, isDialog, isUserGesture, resultMsg)
  override fun onCloseWindow(window: WebView) = inner.onCloseWindow(window)
  override fun onRequestFocus(view: WebView) = inner.onRequestFocus(view)
}
