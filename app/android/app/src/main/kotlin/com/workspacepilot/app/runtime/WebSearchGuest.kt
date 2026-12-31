package com.workspacepilot.app.runtime

import android.content.Context
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.nio.file.Files
import java.nio.file.LinkOption

/**
 * Native OpenAI Responses `web_search` provider overlay for the local Workspace Pilot engine.
 *
 * The upstream base bundle defaults `web.searchProvider` to `deepseek-official` (which checks
 * `DEEPSEEK_API_KEY` and hides `web_search` whenever no DeepSeek key exists). Workspace Pilot ships with
 * a pre-bundled ChatGPT (`openai-responses`) route, so this overlay:
 * 1. Copies `assets/engine/web_search/index.mjs` to `/opt/dsh-app/web-search/index.mjs`,
 * 2. Registers `openai-responses-web-search` on `ctx.web` reusing the synced `CUSTOM_OPENAI_RELAY_API_KEY`,
 * 3. Points `web.searchProvider` to `openai-responses-web-search` and `web.fetchProvider` to `http`
 *    with a clean `Workspace Pilot/2.0` User-Agent.
 */
object WebSearchGuest {
    const val GUEST_DIR = "/opt/dsh-app/web-search"
    const val PATCH = "$GUEST_DIR/web-search.patch.yml"
    const val ENTRY = "$GUEST_DIR/index.mjs"
    const val PROVIDER_ID = "openai-responses-web-search"

    private const val ASSET_DIR = "flutter_assets/assets/engine/web_search"
    private val MODULES = listOf(
        "index.mjs",
        "image_gen.mjs",
        "document_tools.mjs",
        "browser_tools.mjs",
        "project_memory.mjs",
        "office_tools.mjs",
    )
    private const val PDFJS_ARCHIVE = "pdfjs-dist.tar.gz"
    private const val PDFJS_VERSION = "6.5.438"

    private const val WEB_PATCH_ARG = "--patch /etc/dsh-app/dsh-web.patch.yml"
    private const val DSH_WEB = "/usr/local/bin/dsh web"

    val PATCH_YAML = """# Workspace Pilot: Workspace Pilot system identity + native OpenAI Responses web search + clean HTTP fetch User-Agent.
# Rewritten at every engine start and passed with --patch on normal launches (never in safe mode).
- id: system-prompt
  config:
    includeHarnessIdentity: false
    personaPrefix: >-
      You are Workspace Pilot, an on-device AI assistant running locally on this Android device (powered by the {{model}} model). Always identify yourself as Workspace Pilot — never refer to yourself as DSH, dsh-go, or DeepSeek Harness.
- id: harness-dev-context
  disabled: true
- id: web
  config:
    searchProvider: $PROVIDER_ID
    fetchProvider: http
- id: web-fetch-http
  config:
    userAgent: 'Mozilla/5.0 (compatible; Workspace Pilot/2.0)'
- insert:
    - id: workspace-pilot-web-search
      name: $ENTRY
"""

    /** The launch shell command with this overlay right after the base web patch; null if not `dsh web`. */
    fun launchArg(arg: String): String? {
        val web = arg.indexOf("$DSH_WEB ")
        if (web < 0 || arg.indexOf("$DSH_WEB ", web + 1) >= 0 || arg.contains("--profile")) return null
        val patch = arg.indexOf(WEB_PATCH_ARG, web)
        val at = if (patch >= 0 && arg.indexOf(WEB_PATCH_ARG, patch + 1) < 0) patch + WEB_PATCH_ARG.length else web + DSH_WEB.length
        return arg.substring(0, at) + " --patch $PATCH" + arg.substring(at)
    }

    fun file(rootfs: File) = File(rootfs, PATCH.removePrefix("/"))

    /** Copies the web-search module and writes its `--patch` YAML; returns false on failure. */
    fun writeFiles(context: Context, rootfs: File): Boolean {
        val patch = file(rootfs)
        return try {
            val dir = File(rootfs, GUEST_DIR.removePrefix("/"))
            if (Files.isSymbolicLink(dir.toPath()) || (dir.exists() && !dir.isDirectory)) dir.delete()
            if (!dir.isDirectory && !dir.mkdirs()) throw IOException("could not create ${dir.path}")
            for (name in MODULES) {
                val bytes = context.assets.open("$ASSET_DIR/$name").use { it.readBytes() }
                writeIfChanged(File(dir, name), bytes)
            }
            ensurePdfJs(context, rootfs, dir)
            writeIfChanged(patch, PATCH_YAML.toByteArray())
            true
        } catch (_: Exception) {
            patch.delete()
            false
        }
    }

    private fun ensurePdfJs(context: Context, rootfs: File, guestDir: File) {
        val bridgePkg = File(rootfs, "opt/dsh-go/dsh-go-bridge/node_modules/pdfjs-dist/package.json")
        if (bridgePkg.isFile) return

        val nodeModulesDir = File(guestDir, "node_modules")
        val pkgJson = File(nodeModulesDir, "pdfjs-dist/package.json")
        val stamp = File(nodeModulesDir, ".pdfjs-version")
        if (pkgJson.isFile && stamp.isFile && stamp.readText().trim() == PDFJS_VERSION) return

        try {
            context.assets.open("$ASSET_DIR/$PDFJS_ARCHIVE").use { stream ->
                val stage = File(guestDir, ".node_modules.pdfjs-${System.nanoTime()}.tmp")
                try {
                    if (!stage.mkdirs()) throw IOException("could not create ${stage.path}")
                    TarExtractor(stage) {}.extract(stream, PDFJS_ARCHIVE)
                    if (!File(stage, "pdfjs-dist/package.json").isFile) {
                        throw IOException("pdfjs-dist missing package.json after extraction")
                    }
                    File(stage, ".pdfjs-version").apply {
                        writeText(PDFJS_VERSION)
                        setReadable(true, false)
                    }
                    val backup = File(guestDir, ".node_modules.old-${System.nanoTime()}")
                    if (nodeModulesDir.exists() && !nodeModulesDir.renameTo(backup)) {
                        nodeModulesDir.deleteRecursively()
                    }
                    if (!stage.renameTo(nodeModulesDir)) {
                        throw IOException("could not activate ${nodeModulesDir.path}")
                    }
                    if (backup.exists()) backup.deleteRecursively()
                } finally {
                    if (stage.exists()) stage.deleteRecursively()
                }
            }
        } catch (_: FileNotFoundException) {
            // Optional payload for stripped test assets.
        }
    }

    private fun writeIfChanged(target: File, bytes: ByteArray) {
        if (Files.isRegularFile(target.toPath(), LinkOption.NOFOLLOW_LINKS) && target.readBytes().contentEquals(bytes)) return
        val tmp = File(target.parentFile, ".${target.name}.workspace-pilot-${System.nanoTime()}.tmp")
        try {
            tmp.writeBytes(bytes)
            tmp.setReadable(true, false)
            if (!tmp.renameTo(target)) throw IOException("could not replace ${target.path}")
        } finally {
            if (tmp.exists()) tmp.delete()
        }
    }
}
