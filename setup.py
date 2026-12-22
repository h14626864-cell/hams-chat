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
