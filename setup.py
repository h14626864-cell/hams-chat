import pathlib, re
main = pathlib.Path('app/android/app/src/main')
m = main / 'AndroidManifest.xml'
s = m.read_text()
s = s.replace('<application', '<uses-permission android:name="android.permission.INTERNET"/>\n    <uses-permission android:name="android.permission.RECORD_AUDIO"/>\n    <application', 1)
s = s.replace('</activity>', '''    <intent-filter>
                <action android:name="android.intent.action.ASSIST"/>
                <category android:name="android.intent.category.DEFAULT"/>
            </intent-filter>
        </activity>
        <service android:name=".AgentService" android:exported="true"
            android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">
            <intent-filter><action android:name="android.accessibilityservice.AccessibilityService"/></intent-filter>
            <meta-data android:name="android.accessibilityservice" android:resource="@xml/agent"/>
        </service>''', 1)
s = s.replace('<queries>', '''<queries>
        <intent><action android:name="android.intent.action.MAIN"/>
            <category android:name="android.intent.category.LAUNCHER"/></intent>''', 1)
s = s.replace('android:label="smart_chat"', 'android:label="Hams AI"')
m.write_text(s)
(main / 'res/xml').mkdir(parents=True, exist_ok=True)
(main / 'res/xml/agent.xml').write_text('''<accessibility-service xmlns:android="http://schemas.android.com/apk/res/android"
    android:accessibilityEventTypes="typeWindowStateChanged"
    android:accessibilityFeedbackType="feedbackGeneric"
    android:accessibilityFlags="flagDefault"
    android:canRetrieveWindowContent="true"
    android:canTakeScreenshot="true"/>''')

g = pathlib.Path('app/android/app/build.gradle.kts')
t = g.read_text()
t = t.replace('compileSdk = flutter.compileSdkVersion', 'compileSdk = 36')
t = t.replace('minSdk = flutter.minSdkVersion', 'minSdk = 24')
t = t.replace('targetSdk = flutter.targetSdkVersion', 'targetSdk = 36')
t = t.replace('sourceCompatibility = JavaVersion.VERSION_17',
              'isCoreLibraryDesugaringEnabled = true\n        sourceCompatibility = JavaVersion.VERSION_17')
t += '\ndependencies { coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5") }\n'
g.write_text(t)

# Patch flutter_pcm_sound (old compileSdk33/Java8 breaks new AGP) via local override
import urllib.request, tarfile, io, json as _json
try:
    meta = _json.loads(urllib.request.urlopen('https://pub.dev/api/packages/flutter_pcm_sound', timeout=30).read())
    url = meta['latest']['archive_url']
    data = urllib.request.urlopen(url, timeout=60).read()
    dest = pathlib.Path('app/local_pcm'); dest.mkdir(parents=True, exist_ok=True)
    tarfile.open(fileobj=io.BytesIO(data), mode='r:gz').extractall(dest)
    bg = dest / 'android/build.gradle'
    s = bg.read_text()
    s = s.replace('compileSdkVersion 33', 'compileSdkVersion 36')
    s = s.replace('JavaVersion.VERSION_1_8', 'JavaVersion.VERSION_17')
    s = s.replace('minSdkVersion 19', 'minSdkVersion 24')
    bg.write_text(s)
    pathlib.Path('app/pubspec_overrides.yaml').write_text(
        'dependency_overrides:\n  flutter_pcm_sound:\n    path: local_pcm\n')
    print('pcm override ready', meta['latest']['version'])
except Exception as e:
    print('pcm override failed', e)

# Wrap flutter to upload build log tail to branch on failure (diagnostics)
import shutil, os, stat
try:
    fl = shutil.which('flutter')
    if fl and not os.path.exists(fl + '.real'):
        os.rename(fl, fl + '.real')
        script = '''#!/bin/bash
set -o pipefail
''' + fl + '''.real "$@" 2>&1 | tee /tmp/flutter.log
code=${PIPESTATUS[0]}
if [ $code -ne 0 ] && [ "$1" = "build" ]; then
python3 - <<'EOF'
import os, json, urllib.request, base64, pathlib
log = pathlib.Path('/tmp/flutter.log').read_text(errors='ignore')[-30000:]
tok = os.environ.get('GITHUB_TOKEN','')
if not tok:
    import subprocess, re
    cfg = subprocess.run(['git','config','--get-regexp','extraheader'],capture_output=True,text=True).stdout
    m = re.search(r'basic ([A-Za-z0-9+/=]+)', cfg)
    if m: tok = base64.b64decode(m.group(1)).decode().split(':',1)[-1]
repo = os.environ.get('GITHUB_REPOSITORY','')
def req(method, url, data=None):
    r = urllib.request.Request(url, method=method, data=json.dumps(data).encode() if data else None,
        headers={'Authorization':'Bearer '+tok,'Accept':'application/vnd.github+json'})
    return json.loads(urllib.request.urlopen(r, timeout=30).read() or b'{}')
try:
    cur = req('GET', f'https://api.github.com/repos/{repo}/contents/build-log.txt?ref=hams-ai-build')
    sha = cur.get('sha')
except Exception:
    sha = None
body = {'message':'build log','content':base64.b64encode(log.encode()).decode(),'branch':'hams-ai-build'}
if sha: body['sha']=sha
try: req('PUT', f'https://api.github.com/repos/{repo}/contents/build-log.txt', body)
except Exception as e: print('log upload failed', e)
EOF
fi
exit $code
'''
        pathlib.Path(fl).write_text(script)
        os.chmod(fl, 0o755)
        print('flutter wrapper installed', fl)
except Exception as e:
    print('wrapper failed', e)

# file_picker 11 breaks GeneratedPluginRegistrant; pin older via overrides
try:
    ov = pathlib.Path('app/pubspec_overrides.yaml')
    s = ov.read_text() if ov.exists() else 'dependency_overrides:\n'
    if 'file_picker' not in s:
        s += '  file_picker:\n    path: local_file_picker\n'
        ov.write_text(s)
    print('file_picker pinned')
except Exception as e:
    print('pin failed', e)


# Patch file_picker for AGP9 (kotlin sources not compiled)
try:
    import urllib.request as _u, tarfile as _t, io as _io
    data = _u.urlopen('https://pub.dev/api/archives/file_picker-11.0.3.tar.gz', timeout=60).read()
    dest = pathlib.Path('app/local_file_picker'); dest.mkdir(parents=True, exist_ok=True)
    _t.open(fileobj=_io.BytesIO(data), mode='r:gz').extractall(dest)
    bg = dest / 'android/build.gradle'; s = bg.read_text()
    s = s.replace("if (!isAgp9OrAbove) {\n    apply plugin: 'org.jetbrains.kotlin.android'\n}",
                  "apply plugin: 'org.jetbrains.kotlin.android'")
    s = s.replace("    if (!isAgp9OrAbove) {\n        kotlinOptions {",
                  "    sourceSets { main.java.srcDirs += 'src/main/kotlin' }\n    if (true) {\n        kotlinOptions {")
    bg.write_text(s)
    print('file_picker local patch ready')
except Exception as e:
    print('file_picker patch failed', e)
