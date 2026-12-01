#!/usr/bin/env python3
"""Configura la cartella android/ generata da `flutter create` per il Play Store.

- firma release con la chiave di upload letta da android/key.properties
- nome visibile dell'app "PDFForge"

Fallisce in modo esplicito se il template di Flutter cambia, invece di
produrre in silenzio un build firmato con la chiave debug.
"""
import os
import pathlib
import re
import sys

APP_LABEL = "PDFForge"

gradle = pathlib.Path("android/app/build.gradle.kts")
manifest = pathlib.Path("android/app/src/main/AndroidManifest.xml")

if not gradle.exists():
    sys.exit("android/app/build.gradle.kts non trovato: template Flutter non previsto")

src = gradle.read_text()

signing_block = '''
    signingConfigs {
        create("release") {
            val keyProps = java.util.Properties()
            val keyFile = rootProject.file("key.properties")
            if (keyFile.exists()) {
                keyFile.inputStream().use { keyProps.load(it) }
            }
            keyAlias = keyProps.getProperty("keyAlias")
            keyPassword = keyProps.getProperty("keyPassword")
            storeFile = keyProps.getProperty("storeFile")?.let { file(it) }
            storePassword = keyProps.getProperty("storePassword")
        }
    }

    buildTypes {'''

if os.environ.get("SKIP_SIGNING") == "1":
    print("SKIP_SIGNING=1: build release firmato con la chiave debug (non valido per il Play Store)")
elif 'create("release")' not in src:
    if src.count("    buildTypes {") != 1:
        sys.exit("blocco buildTypes non trovato in build.gradle.kts")
    src = src.replace("    buildTypes {", signing_block.lstrip("\n"), 1)

if os.environ.get("SKIP_SIGNING") != "1":
    src, n = re.subn(
        r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)',
        'signingConfig = signingConfigs.getByName("release")',
        src,
    )
    if n == 0 and 'signingConfigs.getByName("release")' not in src:
        sys.exit("signingConfig debug non trovato nel blocco release")
    gradle.write_text(src)

if manifest.exists():
    m = manifest.read_text()
    m = re.sub(r'android:label="[^"]*"', f'android:label="{APP_LABEL}"', m, count=1)
    # Internet serve solo per scaricare una volta il modello OCR, su richiesta
    # dell'utente. Nessun documento viene inviato.
    if "android.permission.INTERNET" not in m:
        m = m.replace(
            "<application",
            '<uses-permission android:name="android.permission.INTERNET"/>\n    <application',
            1,
        )
    manifest.write_text(m)

# R8 non deve eliminare le classi Java di ONNX Runtime usate via JNI dall'OCR.
proguard = pathlib.Path("android/app/proguard-rules.pro")
rules = proguard.read_text() if proguard.exists() else ""
if "ai.onnxruntime" not in rules:
    rules += "\n-keep class ai.onnxruntime.** { *; }\n-dontwarn ai.onnxruntime.**\n"
    proguard.write_text(rules)

print("android/ configurato: firma release + label", APP_LABEL)

# Alcuni plugin (onnxruntime per l'OCR) compilano ancora contro android-33,
# mentre le dipendenze AndroidX richiedono almeno 34: si alza il compileSdk
# delle librerie Android che restano indietro.
root_gradle = pathlib.Path("android/build.gradle.kts")
if root_gradle.exists():
    rg = root_gradle.read_text()
    marker = "// pdfforge: compileSdk minimo per i plugin"
    if marker not in rg:
        block = f"""
{marker}
subprojects {{
    val raiseCompileSdk: Project.() -> Unit = {{
        extensions.findByType(com.android.build.api.dsl.CommonExtension::class.java)?.let {{ android ->
            val current = android.compileSdk ?: 0
            if (current < 36) android.compileSdk = 36
        }}
    }}
    if (state.executed) raiseCompileSdk() else afterEvaluate {{ raiseCompileSdk() }}
}}
"""
        anchor = "subprojects {\n    project.evaluationDependsOn"
        if anchor in rg:
            rg = rg.replace(anchor, block.lstrip("\n") + "\n" + anchor, 1)
        else:
            rg += block
        root_gradle.write_text(rg)
        print("compileSdk minimo 36 per i plugin")
