// Build entry points for scripts/resolve-test/resolve-test.sh. The script copies this file into the
// Assets/Editor folder of a throwaway project; it is not part of the package.
//
//   Unity -batchmode -quit -projectPath P -executeMethod ResolveTest.Android
//   Unity -batchmode -quit -projectPath P -executeMethod ResolveTest.IOS
//
// Environment:
//   RESOLVE_OUT         output path (APK file, or Xcode project folder)
//   RESOLVE_IOS_SDK     "simulator" to build the Xcode project for the iOS Simulator
//   RESOLVE_IOS_APPEND  "1" to export over an existing Xcode project (Unity's Append)
using System;
using System.IO;
using System.Linq;
using System.Reflection;
using UnityEditor;
using UnityEditor.Build.Reporting;
using UnityEditor.SceneManagement;
using UnityEngine;

public static class ResolveTest
{
    private const string ScenePath = "Assets/Scenes/Main.unity";
    private const string LogPrefix = "RESOLVE-TEST: ";

    public static void Android()
    {
        Run(() =>
        {
            EditorUserBuildSettings.SwitchActiveBuildTarget(BuildTargetGroup.Android, BuildTarget.Android);
            PlayerSettings.SetApplicationIdentifier(BuildTargetGroup.Android, "io.velocity.resolvetest");
            PlayerSettings.Android.minSdkVersion = (AndroidSdkVersions)24;
            PlayerSettings.SetScriptingBackend(BuildTargetGroup.Android, ScriptingImplementation.IL2CPP);
            PlayerSettings.Android.targetArchitectures = AndroidArchitecture.ARM64;
            // Publishers ship release builds with R8 on, so the adapters' keep rules are part of the test.
            PlayerSettings.Android.minifyRelease = true;
            EditorUserBuildSettings.buildAppBundle = false;
            EditorUserBuildSettings.development = false;
            ResolveAndroid();
            return Build(BuildTarget.Android, Env("RESOLVE_OUT") ?? "Build/resolve-test.apk", BuildOptions.None);
        });
    }

    public static void IOS()
    {
        Run(() =>
        {
            EditorUserBuildSettings.SwitchActiveBuildTarget(BuildTargetGroup.iOS, BuildTarget.iOS);
            PlayerSettings.SetApplicationIdentifier(BuildTargetGroup.iOS, "io.velocity.resolvetest");
            PlayerSettings.iOS.targetOSVersionString = "15.0";
            PlayerSettings.iOS.sdkVersion = Env("RESOLVE_IOS_SDK") == "simulator" ? iOSSdkVersion.SimulatorSDK : iOSSdkVersion.DeviceSDK;
            // Unity builds the simulator player for x86_64 by default; Apple silicon Macs (this one and
            // GitHub's macOS runners) run arm64 simulators.
            PlayerSettings.iOS.simulatorSdkArchitecture = AppleMobileArchitectureSimulator.ARM64;
            var options = Env("RESOLVE_IOS_APPEND") == "1" ? BuildOptions.AcceptExternalModificationsToPlayer : BuildOptions.None;
            return Build(BuildTarget.iOS, Env("RESOLVE_OUT") ?? "Build/ios", options);
        });
    }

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
