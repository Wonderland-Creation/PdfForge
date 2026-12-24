#!/usr/bin/env python3
"""Configura la cartella android/ generata da `flutter create` per il Play Store.

- firma release con la chiave di upload letta da android/key.properties
- nome visibile e icona dell'app
- "Apri con", app predefinita per i PDF, NFC per la CIE
- codice Kotlin di tool/android

Fallisce in modo esplicito se il template di Flutter cambia, invece di
produrre in silenzio un build firmato con la chiave debug.
"""
import os
import pathlib
import re
import shutil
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

# --------------------------------------------------------------- manifest

# Tipi con cui le altre app annunciano un PDF.
PDF_TYPES = """
                <data android:mimeType="application/pdf"/>
                <data android:mimeType="application/x-pdf"/>"""

# Alcuni gestori file danno un tipo generico: vale solo se il nome finisce in
# .pdf. pathPattern si ferma al primo punto, quindi serve una riga per punto.
PDF_NAMES = "".join(
    f"""
                <data android:pathPattern=".*{chr(92) * 2}.{ext}"/>
                <data android:pathPattern=".*{chr(92) * 2}..*{chr(92) * 2}.{ext}"/>
                <data android:pathPattern=".*{chr(92) * 2}..*{chr(92) * 2}..*{chr(92) * 2}.{ext}"/>"""
    for ext in ("pdf", "PDF")
)

SCHEMES = """
                <data android:scheme="content"/>
                <data android:scheme="file"/>"""

FILTERS = f"""
            <!-- "Apri con" e app predefinita per i PDF -->
            <intent-filter>
                <action android:name="android.intent.action.VIEW"/>
                <action android:name="android.intent.action.EDIT"/>
                <category android:name="android.intent.category.DEFAULT"/>
                <category android:name="android.intent.category.BROWSABLE"/>{SCHEMES}{PDF_TYPES}
            </intent-filter>
            <intent-filter>
                <action android:name="android.intent.action.VIEW"/>
                <category android:name="android.intent.category.DEFAULT"/>
                <category android:name="android.intent.category.BROWSABLE"/>{SCHEMES}
                <data android:host="*"/>
                <data android:mimeType="application/octet-stream"/>{PDF_NAMES}
            </intent-filter>
            <!-- "Condividi": un PDF si apre, più PDF si uniscono -->
            <intent-filter>
                <action android:name="android.intent.action.SEND"/>
                <action android:name="android.intent.action.SEND_MULTIPLE"/>
                <category android:name="android.intent.category.DEFAULT"/>{PDF_TYPES}
            </intent-filter>
        </activity>"""

PROVIDER = """
        <!-- Solo un PDF di prova, per la scelta dell'app predefinita -->
        <provider
            android:name=".SampleProvider"
            android:authorities="${applicationId}.sample"
            android:exported="false"
            android:grantUriPermissions="true"/>
    </application>"""

BEFORE_APPLICATION = """<!-- Internet serve solo per scaricare una volta il modello OCR, su
         richiesta dell'utente. Nessun documento viene inviato. -->
    <uses-permission android:name="android.permission.INTERNET"/>
    <!-- Firma con la carta d'identità elettronica -->
    <uses-permission android:name="android.permission.NFC"/>
    <uses-feature android:name="android.hardware.nfc" android:required="false"/>
    <application"""

QUERY = """<queries>
        <!-- Per sapere quale app apre oggi i PDF -->
        <intent>
            <action android:name="android.intent.action.VIEW"/>
            <data android:scheme="content" android:mimeType="application/pdf"/>
        </intent>"""

m = manifest.read_text()
if "SampleProvider" not in m:
    for anchor in ("<application", "</activity>", "</application>"):
        if anchor not in m:
            sys.exit(f"{anchor} non trovato in AndroidManifest.xml")
    m = re.sub(r'android:label="[^"]*"', f'android:label="{APP_LABEL}"', m, count=1)
    m = m.replace("<application", BEFORE_APPLICATION, 1)
    if "<queries>" in m:
        m = m.replace("<queries>", QUERY, 1)
    else:
        m = m.replace("</manifest>", f"    {QUERY}\n    </queries>\n</manifest>", 1)
    # la prima </activity> è MainActivity nel template di flutter create
    m = re.sub(r"[ \t]*</activity>", lambda _: FILTERS.lstrip("\n"), m, count=1)
    m = re.sub(r"[ \t]*</application>", lambda _: PROVIDER.lstrip("\n"), m, count=1)
    manifest.write_text(m)

# ------------------------------------------------------- codice e icona

here = pathlib.Path(__file__).parent / "android"
activities = list(pathlib.Path("android/app/src/main").rglob("MainActivity.kt"))
if len(activities) != 1:
    sys.exit(f"MainActivity.kt atteso 1, trovati {len(activities)}")
for source in here.glob("*.kt"):
    shutil.copy(source, activities[0].parent / source.name)
res = pathlib.Path("android/app/src/main/res")
shutil.copytree(here / "res", res, dirs_exist_ok=True)
print("manifest, codice Kotlin e icona:", activities[0].parent)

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
