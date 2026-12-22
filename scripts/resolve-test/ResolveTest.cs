// Build entry points for scripts/resolve-test/resolve-test.sh. The script copies this file into the
// Assets/Editor folder of a throwaway project; it is not part of the package.
//
//   Unity -batchmode -quit -projectPath P -executeMethod ResolveTest.Android
//   Unity -batchmode -quit -projectPath P -executeMethod ResolveTest.IOS
//   Unity -projectPath P, with RESOLVE_EDITOR_FLOW=1               (the Editor window, no -batchmode)
//
// Android and IOS resolve the Android dependencies by calling the resolver, then build.
//
// EditorFlow does what a publisher does in the Editor window, with the Editor's own tools:
//   0. Lets the Editor settle: the host plugins' own pending resolution runs first (answering the
//      resolver's prompt), as in a publisher's project that already builds.
//   1. Installs the package: Assets > Import Package (RESOLVE_INSTALL_UNITYPACKAGE), or Package
//      Manager > Install package from git URL (RESOLVE_INSTALL_GIT). Over an older version, this is
//      the publisher's update.
//   2. Android: waits for the resolver's automatic resolution, with no call from this script, and
//      reports whether it wrote RESOLVE_EXPECT_SPEC into mainTemplate.gradle. When the resolver asks
//      first (Unity's External Dependency Manager does by default: "Run auto-resolution now?"),
//      presses its Resolve button after a few seconds, as the publisher does.
//   3. Builds, with no resolver call: the resolver's own pre-build step runs as on a publisher's
//      Build. The build must succeed.
//   4. Android: empties the resolver's block in mainTemplate.gradle and chooses Assets > External
//      Dependency Manager > Android Resolver > Force Resolve, which must write the line again.
// It keeps its state in SessionState, because installing the package reloads the script domain.
//
// Environment:
//   RESOLVE_OUT         output path (APK file, or Xcode project folder)
//   RESOLVE_IOS_SDK     "simulator" to build the Xcode project for the iOS Simulator
//   RESOLVE_IOS_APPEND  "1" to export over an existing Xcode project (Unity's Append)
//   RESOLVE_MINIFY      "0" to build the APK without R8
//   EditorFlow only:
//   RESOLVE_PLATFORM    android or ios
//   RESOLVE_INSTALL_UNITYPACKAGE, RESOLVE_INSTALL_GIT   what to install (one of them)
//   RESOLVE_DEPS_FILE   the package's dependencies file as Unity sees it (Assets/... or Packages/...)
//   RESOLVE_EXPECT_SPEC the line the resolver must write, such as io.velocity:max-mediation:[0.14.0.0]
//   RESOLVE_EXPECT_VERSION   the version in the installed package's package.json, such as 140000.0.0
using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text.RegularExpressions;
using UnityEditor;
using UnityEditor.Build.Reporting;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.UIElements;

[InitializeOnLoad]
public static class ResolveTest
{
    private const string ScenePath = "Assets/Scenes/Main.unity";
    private const string LogPrefix = "RESOLVE-TEST: ";
    private const string MainTemplate = "Assets/Plugins/Android/mainTemplate.gradle";
    private const string ForceResolveMenu = "Assets/External Dependency Manager/Android Resolver/Force Resolve";

    public static void Android()
    {
        Run(() =>
        {
            ConfigureAndroid();
            ResolveAndroid();
            return Build(BuildTarget.Android, Env("RESOLVE_OUT") ?? "Build/resolve-test.apk", BuildOptions.None);
        });
    }

    public static void IOS()
    {
        Run(() =>
        {
            ConfigureIOS();
            return BuildIOS();
        });
    }

    private static void ConfigureAndroid()
    {
        EditorUserBuildSettings.SwitchActiveBuildTarget(BuildTargetGroup.Android, BuildTarget.Android);
        PlayerSettings.SetApplicationIdentifier(BuildTargetGroup.Android, "io.velocity.resolvetest");
        PlayerSettings.Android.minSdkVersion = (AndroidSdkVersions)24;
        PlayerSettings.SetScriptingBackend(BuildTargetGroup.Android, ScriptingImplementation.IL2CPP);
        PlayerSettings.Android.targetArchitectures = AndroidArchitecture.ARM64;
        // Publishers ship release builds with R8 on, so the adapters' keep rules are part of the test.
        // RESOLVE_MINIFY=0 turns it off (the older version's build in an update test).
        PlayerSettings.Android.minifyRelease = Env("RESOLVE_MINIFY") != "0";
        EditorUserBuildSettings.buildAppBundle = false;
        EditorUserBuildSettings.development = false;
    }

    private static void ConfigureIOS()
    {
        EditorUserBuildSettings.SwitchActiveBuildTarget(BuildTargetGroup.iOS, BuildTarget.iOS);
        PlayerSettings.SetApplicationIdentifier(BuildTargetGroup.iOS, "io.velocity.resolvetest");
        PlayerSettings.iOS.targetOSVersionString = "15.0";
        PlayerSettings.iOS.sdkVersion = Env("RESOLVE_IOS_SDK") == "simulator" ? iOSSdkVersion.SimulatorSDK : iOSSdkVersion.DeviceSDK;
        // Unity builds the simulator player for x86_64 by default; Apple silicon Macs (this one and
        // GitHub's macOS runners) run arm64 simulators.
        PlayerSettings.iOS.simulatorSdkArchitecture = AppleMobileArchitectureSimulator.ARM64;
    }

    private static bool BuildIOS()
    {
        var options = Env("RESOLVE_IOS_APPEND") == "1" ? BuildOptions.AcceptExternalModificationsToPlayer : BuildOptions.None;
        return Build(BuildTarget.iOS, Env("RESOLVE_OUT") ?? "Build/ios", options);
    }

    // ── EditorFlow ──

    private const string StepKey = "ResolveTest.EditorFlow.Step";
    private const string StartedKey = "ResolveTest.EditorFlow.Started";
    private const string SinceKey = "ResolveTest.EditorFlow.Since";
    private const string FailedKey = "ResolveTest.EditorFlow.Failed";
    private const string PromptSeenKey = "ResolveTest.EditorFlow.PromptSeen";
    private const double StepTimeoutSeconds = 600;
    private const double AutoResolutionTimeoutSeconds = 180;
    private const double PromptReadingSeconds = 5;

    private enum Step { Off, Settle, Install, WaitForPackage, WaitForAutoResolution, Build, ForceResolve, WaitForForceResolve }

    // Runs after every domain reload: picks the flow up where it was.
    static ResolveTest()
    {
        if (Env("RESOLVE_EDITOR_FLOW") != "1" || Application.isBatchMode || AssetDatabase.IsAssetImportWorkerProcess()) return;
        if ((Step)SessionState.GetInt(StepKey, 0) != Step.Off || !SessionState.GetBool(StartedKey, false))
            EditorApplication.update += Tick;
    }

    private static void EditorFlow()
    {
        SessionState.SetBool(StartedKey, true);
        Log("EditorFlow: started in the Editor window");
        GoTo(Step.Settle);
    }

    private static void GoTo(Step step)
    {
        SessionState.SetInt(StepKey, (int)step);
        SessionState.SetFloat(SinceKey, (float)EditorApplication.timeSinceStartup);
        Log("EditorFlow: " + step);
    }

    private static double InStep => EditorApplication.timeSinceStartup - SessionState.GetFloat(SinceKey, 0);

    private static void Fail(string message)
    {
        Log("EditorFlow FAILED: " + message);
        SessionState.SetBool(FailedKey, true);
    }

    private static void Finish(bool ok, string message)
    {
        Log("EditorFlow " + (ok ? "passed" : "FAILED") + ": " + message);
        SessionState.EraseInt(StepKey);
        EditorApplication.update -= Tick;
        EditorApplication.Exit(ok ? 0 : 1);
    }

    private static bool Busy => EditorApplication.isCompiling || EditorApplication.isUpdating;

    private static void Tick()
    {
        var step = (Step)SessionState.GetInt(StepKey, 0);
        if (Busy)
        {
            if (step == Step.Settle) SessionState.SetFloat(SinceKey, (float)EditorApplication.timeSinceStartup);
            return;
        }
        var android = Env("RESOLVE_PLATFORM") == "android";
        try
        {
            switch (step)
            {
                case Step.Off:
                    EditorFlow();
                    break;

                case Step.Settle:
                    // 30 seconds with no prompt and nothing compiling or importing.
                    if (AnswerResolverPrompt(0)) SessionState.SetFloat(SinceKey, (float)EditorApplication.timeSinceStartup);
                    else if (InStep > 30) GoTo(Step.Install);
                    break;

                case Step.Install:
                    if (android) ConfigureAndroid(); else ConfigureIOS();
                    var unitypackage = Env("RESOLVE_INSTALL_UNITYPACKAGE");
                    var git = Env("RESOLVE_INSTALL_GIT");
                    GoTo(Step.WaitForPackage);
                    if (unitypackage != null)
                    {
                        Log("EditorFlow: Assets > Import Package > " + unitypackage);
                        AssetDatabase.ImportPackage(unitypackage, false);
                    }
                    else if (git != null)
                    {
                        Log("EditorFlow: Package Manager > Install package from git URL > " + git);
                        UnityEditor.PackageManager.Client.Add(git);
                    }
                    else Finish(false, "set RESOLVE_INSTALL_UNITYPACKAGE or RESOLVE_INSTALL_GIT");
                    break;

                case Step.WaitForPackage:
                    var deps = Path.GetFullPath(Env("RESOLVE_DEPS_FILE"));
                    // package.json is next to Editor/. Its version tells an update from the package it replaces
                    // when both pin the same adapter.
                    var manifest = Path.Combine(Path.GetDirectoryName(Path.GetDirectoryName(deps)), "package.json");
                    var version = "\"version\"\\s*:\\s*\"" + Regex.Escape(Env("RESOLVE_EXPECT_VERSION")) + "\"";
                    if (File.Exists(deps) && File.ReadAllText(deps).Contains(Env("RESOLVE_EXPECT_SPEC")) &&
                        File.Exists(manifest) && Regex.IsMatch(File.ReadAllText(manifest), version))
                    {
                        Log("EditorFlow: package version " + Env("RESOLVE_EXPECT_VERSION") + " is installed (" + Env("RESOLVE_DEPS_FILE") + ")");
                        GoTo(android ? Step.WaitForAutoResolution : Step.Build);
                    }
                    else if (InStep > StepTimeoutSeconds) Finish(false, "the package did not install: " + deps + " does not declare " +
                        Env("RESOLVE_EXPECT_SPEC") + ", or " + manifest + " is not version " + Env("RESOLVE_EXPECT_VERSION"));
                    break;

                case Step.WaitForAutoResolution:
                    AnswerResolverPrompt(PromptReadingSeconds);
                    if (TemplateDeclaresOnly(out var found))
                    {
                        Log("EditorFlow: " + MainTemplate + " declares " + Env("RESOLVE_EXPECT_SPEC") + " " + (int)InStep + " s after the install");
                        GoTo(Step.Build);
                    }
                    else if (InStep > AutoResolutionTimeoutSeconds)
                    {
                        // Reported, not failed here: the build below shows whether the publisher is affected.
                        Log("EditorFlow: AUTO-RESOLUTION-MISSED: " + (int)InStep + " s after the install, " + MainTemplate +
                            " does not declare " + Env("RESOLVE_EXPECT_SPEC") + " (it declares: " + found + ")");
                        GoTo(Step.Build);
                    }
                    break;

                case Step.Build:
                    var built = android
                        ? Build(BuildTarget.Android, Env("RESOLVE_OUT") ?? "Build/resolve-test.apk", BuildOptions.None)
                        : BuildIOS();
                    if (!built) Fail("the build failed");
                    else if (android)
                        Log("EditorFlow: after the build, " + MainTemplate + (TemplateDeclaresOnly(out found) ? " declares " : " does not declare ") +
                            Env("RESOLVE_EXPECT_SPEC") + " (" + found + ")");
                    if (android) GoTo(Step.ForceResolve);
                    else Done();
                    break;

                case Step.ForceResolve:
                    EmptyResolverBlock();
                    Log("EditorFlow: " + ForceResolveMenu);
                    if (!EditorApplication.ExecuteMenuItem(ForceResolveMenu))
                    {
                        Fail("the menu item " + ForceResolveMenu + " does not exist");
                        Done();
                        break;
                    }
                    GoTo(Step.WaitForForceResolve);
                    break;

                case Step.WaitForForceResolve:
                    AnswerResolverPrompt(0);
                    if (TemplateDeclaresOnly(out found))
                    {
                        Log("EditorFlow: Force Resolve wrote " + Env("RESOLVE_EXPECT_SPEC") + " into " + MainTemplate + " after " + (int)InStep + " s");
                        Done();
                    }
                    else if (InStep > StepTimeoutSeconds)
                    {
                        Fail("Force Resolve did not write " + Env("RESOLVE_EXPECT_SPEC") + " into " + MainTemplate + " (it declares: " + found + ")");
                        Done();
                    }
                    break;
            }
        }
        catch (Exception e)
        {
            Finish(false, "exception: " + e);
        }
    }

    private static void Done()
    {
        var failed = SessionState.GetBool(FailedKey, false);
        Finish(!failed, failed ? "a step above failed" : "every step passed");
    }

    // Unity's External Dependency Manager asks before it resolves automatically, in a window with
    // Always Resolve, Skip and Resolve buttons. Press Resolve, with the button's own submit event,
    // once the window has been open for readingSeconds. Other open windows are logged every 30
    // seconds, in case a different prompt blocks the flow.
    private static double lastWindowLog;

    private static bool AnswerResolverPrompt(double readingSeconds)
    {
        foreach (var window in Resources.FindObjectsOfTypeAll<EditorWindow>())
        {
            var resolve = window.rootVisualElement?.Q<Button>("resolveButton");
            var edm4u = window.GetType().FullName == "Google.DialogWindow";
            if (resolve == null && !edm4u) continue;
            var seen = SessionState.GetFloat(PromptSeenKey, 0);
            if (seen == 0)
            {
                SessionState.SetFloat(PromptSeenKey, (float)EditorApplication.timeSinceStartup);
                return true;
            }
            if (EditorApplication.timeSinceStartup - seen < readingSeconds) return true;
            SessionState.EraseFloat(PromptSeenKey);
            if (edm4u)
            {
                AnswerEdm4uDialog(window);
                return true;
            }
            var message = window.rootVisualElement.Q<Label>("message")?.text;
            Log("EditorFlow: the resolver asks \"" + message + "\" (" + window.titleContent.text + "); pressing Resolve");
            using (var submit = NavigationSubmitEvent.GetPooled())
            {
                submit.target = resolve;
                resolve.SendEvent(submit);
            }
            return true;
        }
        if (EditorApplication.timeSinceStartup - lastWindowLog > 30)
        {
            lastWindowLog = EditorApplication.timeSinceStartup;
            var titles = Resources.FindObjectsOfTypeAll<EditorWindow>().Select(w => w.GetType().Name + " \"" + w.titleContent.text + "\"");
            Log("EditorFlow: open windows: " + string.Join(", ", titles));
        }
        return false;
    }

    // Google's EDM4U draws its dialogs with IMGUI, which has no button to send an event to. This does what
    // DialogWindow.RenderOptionButtons does on a click, with the option the dialog proposes.
    private static void AnswerEdm4uDialog(EditorWindow window)
    {
        const BindingFlags Fields = BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public;
        var context = window.GetType().GetField("dialogContext", Fields)?.GetValue(window);
        object Get(string name) => context?.GetType().GetField(name, Fields)?.GetValue(context);
        var option = Get("DefaultOption");
        Log("EditorFlow: the resolver asks \"" + Get("Title") + "\"; answering " + option);
        if (option != null) window.GetType().GetField("selectedOption", Fields)?.SetValue(window, option);
        if (Get("CompleteAction") is Delegate complete) complete.DynamicInvoke(option);
        window.Close();
    }

    // The Velocity adapter lines in mainTemplate.gradle: true when there is exactly one, the expected one.
    private static bool TemplateDeclaresOnly(out string found)
    {
        var spec = Env("RESOLVE_EXPECT_SPEC");
        var artifact = spec.Substring(0, spec.LastIndexOf(':') + 1);
        var lines = File.Exists(MainTemplate)
            ? File.ReadAllLines(MainTemplate).Where(l => l.Contains(artifact)).Select(l => l.Trim()).ToArray()
            : new string[0];
        found = lines.Length == 0 ? "nothing" : string.Join(" | ", lines);
        return lines.Length == 1 && lines[0].Contains(spec);
    }

    // The state a publisher's template is in before any resolution: the resolver's block is empty.
    private static void EmptyResolverBlock()
    {
        var text = File.ReadAllText(MainTemplate);
        var emptied = Regex.Replace(text, @"(// Android Resolver Dependencies Start\r?\n)[\s\S]*?(// Android Resolver Dependencies End)", "$1$2");
        if (emptied == text) throw new Exception("no Android Resolver dependencies block in " + MainTemplate);
        File.WriteAllText(MainTemplate, emptied);
        AssetDatabase.Refresh();
        Log("EditorFlow: emptied the Android Resolver block in " + MainTemplate);
    }

    private static void Log(string message) => Debug.Log(LogPrefix + message);

    private static void Run(Func<bool> body)
    {
        var ok = false;
        try
        {
            ok = body();
        }
        catch (Exception e)
        {
            Debug.Log(LogPrefix + "exception: " + e);
        }
        EditorApplication.Exit(ok ? 0 : 1);
    }

    // A clean project has no scene, and a build needs one.
    private static string EnsureScene()
    {
        if (!File.Exists(ScenePath))
        {
            Directory.CreateDirectory(Path.GetDirectoryName(ScenePath));
            var scene = EditorSceneManager.NewScene(NewSceneSetup.DefaultGameObjects, NewSceneMode.Single);
            EditorSceneManager.SaveScene(scene, ScenePath);
        }
        return ScenePath;
    }

    // The resolver also runs before an Android build, but asynchronously in batch mode on some
    // versions. Resolving here makes the result part of the log and fails early.
    private static void ResolveAndroid()
    {
        var resolver = AppDomain.CurrentDomain.GetAssemblies()
            .Select(a => a.GetType("GooglePlayServices.PlayServicesResolver", false))
            .FirstOrDefault(t => t != null);
        if (resolver == null) throw new Exception("the External Dependency Manager is not loaded");
        var resolveSync = resolver.GetMethod("ResolveSync", BindingFlags.Public | BindingFlags.Static, null, new[] { typeof(bool) }, null);
        if (resolveSync == null) throw new Exception("PlayServicesResolver.ResolveSync(bool) not found");
        if (!(bool)resolveSync.Invoke(null, new object[] { true }))
            throw new Exception("Android dependency resolution failed, see the log above");
        AssetDatabase.Refresh();
        Debug.Log(LogPrefix + "Android dependencies resolved");
    }

    // MAX Ad Review (AppLovin's Quality Service) needs the publisher's AppLovin SDK key, and without
    // one it logs a build error. The test project has no key, so turn it off when MAX is installed.
    private static void TurnOffMaxAdReview()
    {
        var settings = AppDomain.CurrentDomain.GetAssemblies()
            .Select(a => a.GetType("AppLovinSettings", false))
            .FirstOrDefault(t => t != null);
        if (settings == null) return;
        var instance = settings.GetProperty("Instance", BindingFlags.Public | BindingFlags.Static)?.GetValue(null);
        var enabled = settings.GetProperty("QualityServiceEnabled", BindingFlags.Public | BindingFlags.Instance);
        if (instance == null || enabled == null) throw new Exception("AppLovinSettings.Instance.QualityServiceEnabled not found");
        enabled.SetValue(instance, false);
        Debug.Log(LogPrefix + "MAX Ad Review turned off");
    }

    // Google Mobile Ads stops the build without an AdMob app ID. Use Google's public sample app ID.
    private const string SampleAndroidAppId = "ca-app-pub-3940256099942544~3347511713";
    private const string SampleIosAppId = "ca-app-pub-3940256099942544~1458002511";

    private static void SetSampleAdMobAppIds()
    {
        var settings = AppDomain.CurrentDomain.GetAssemblies()
            .Select(a => a.GetType("GoogleMobileAds.Editor.GoogleMobileAdsSettings", false))
            .FirstOrDefault(t => t != null);
        if (settings == null) return;
        var instance = settings.GetMethod("LoadInstance", BindingFlags.NonPublic | BindingFlags.Public | BindingFlags.Static)?.Invoke(null, null);
        var android = settings.GetProperty("GoogleMobileAdsAndroidAppId", BindingFlags.Public | BindingFlags.Instance);
        var ios = settings.GetProperty("GoogleMobileAdsIOSAppId", BindingFlags.Public | BindingFlags.Instance);
        if (instance == null || android == null || ios == null) throw new Exception("GoogleMobileAdsSettings app ID properties not found");
        android.SetValue(instance, SampleAndroidAppId);
        ios.SetValue(instance, SampleIosAppId);
        EditorUtility.SetDirty((UnityEngine.Object)instance);
        AssetDatabase.SaveAssets();
        Debug.Log(LogPrefix + "AdMob app IDs set to Google's sample app");
    }

    private static bool Build(BuildTarget target, string outPath, BuildOptions options)
    {
        TurnOffMaxAdReview();
        SetSampleAdMobAppIds();
        var report = BuildPipeline.BuildPlayer(new BuildPlayerOptions
        {
            scenes = new[] { EnsureScene() },
            locationPathName = outPath,
            target = target,
            options = options,
        });
        foreach (var step in report.steps)
            foreach (var message in step.messages.Where(m => m.type == LogType.Error || m.type == LogType.Exception))
                Debug.Log(LogPrefix + "error in \"" + step.name + "\": " + message.content);
        var ok = report.summary.result == BuildResult.Succeeded
            && report.summary.totalErrors == 0
            && (File.Exists(outPath) || Directory.Exists(outPath));
        Debug.Log(LogPrefix + target + " build " + (ok ? "succeeded" : "FAILED") + " (" + report.summary.result + ", " +
            report.summary.totalErrors + " errors), output " + outPath);
        return ok;
    }

    private static string Env(string name)
    {
        var value = Environment.GetEnvironmentVariable(name);
        return string.IsNullOrEmpty(value) ? null : value;
    }
}
