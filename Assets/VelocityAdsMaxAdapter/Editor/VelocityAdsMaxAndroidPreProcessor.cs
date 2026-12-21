using System.IO;
using UnityEditor;
using UnityEditor.Build;
using UnityEditor.Build.Reporting;

namespace VelocityAds.MaxAdapter.Editor
{
    /// <summary>
    /// Stops an Android build whose main Gradle template does not declare the adapter. The adapter
    /// supports only Gradle template mode, where the External Dependency Manager writes the dependency
    /// into Assets/Plugins/Android/mainTemplate.gradle.
    /// </summary>
    internal sealed class VelocityAdsMaxAndroidPreProcessor : IPreprocessBuildWithReport
    {
        private const string MainTemplatePath = "Assets/Plugins/Android/mainTemplate.gradle";
        private const string AdapterArtifact = "io.velocity:max-mediation";

        // After the External Dependency Manager's own pre-build resolution.
        public int callbackOrder => 1000;

        public void OnPreprocessBuild(BuildReport report)
        {
            if (report.summary.platform != BuildTarget.Android) return;
            if (File.Exists(MainTemplatePath) && File.ReadAllText(MainTemplatePath).Contains(AdapterArtifact)) return;

            throw new BuildFailedException("[Velocity Ads MAX Adapter] " + MainTemplatePath + " does not declare " +
                AdapterArtifact + ", so MAX cannot load Velocity ads. Turn on Custom Main Gradle Template and Custom " +
                "Gradle Properties Template in Project Settings > Player > Android > Publishing Settings, check that Patch mainTemplate.gradle is on " +
                "in Assets > External Dependency Manager > Android Resolver > Settings, run Force Resolve, then build again.");
        }
    }
}
