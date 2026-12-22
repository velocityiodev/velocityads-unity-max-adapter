using System;
using System.IO;
using System.Xml;
using UnityEditor;
using UnityEditor.Build;
using UnityEditor.Build.Reporting;

namespace VelocityAds.MaxAdapter.Editor
{
    /// <summary>
    /// Stops an Android build whose main Gradle template does not declare the adapter at the version this
    /// package pins, for example after an update with automatic resolution turned off. The adapter
    /// supports only Gradle template mode, where the External Dependency Manager writes the dependency
    /// into Assets/Plugins/Android/mainTemplate.gradle.
    /// </summary>
    internal sealed class VelocityAdsMaxAndroidPreProcessor : IPreprocessBuildWithReport
    {
        private const string MainTemplatePath = "Assets/Plugins/Android/mainTemplate.gradle";
        private const string AdapterArtifact = "io.velocity:max-mediation";
        private const string DependenciesFile = "VelocityAdsMaxDependencies.xml";

        // After the External Dependency Manager's own pre-build resolution.
        public int callbackOrder => 1000;

        public void OnPreprocessBuild(BuildReport report)
        {
            if (report.summary.platform != BuildTarget.Android) return;
            // The resolver writes the spec as it is in the dependencies file: io.velocity:max-mediation:[<version>].
            var expected = PinnedAdapterSpec() ?? AdapterArtifact;
            if (File.Exists(MainTemplatePath) && File.ReadAllText(MainTemplatePath).Contains(expected)) return;

            throw new BuildFailedException("[Velocity Ads MAX Adapter] " + MainTemplatePath + " does not declare " +
                expected + ", so MAX cannot load Velocity ads. Turn on Custom Main Gradle Template and Custom " +
                "Gradle Properties Template in Project Settings > Player > Android > Publishing Settings, check that Patch mainTemplate.gradle is on " +
                "in Assets > External Dependency Manager > Android Resolver > Settings, run Force Resolve, then build again.");
        }

        // The Android adapter as this package's dependencies file pins it, or null when the file is not found.
        private static string PinnedAdapterSpec()
        {
            foreach (var guid in AssetDatabase.FindAssets(Path.GetFileNameWithoutExtension(DependenciesFile), new[] { "Assets", "Packages" }))
            {
                var assetPath = AssetDatabase.GUIDToAssetPath(guid);
                if (!assetPath.EndsWith("/Editor/" + DependenciesFile, StringComparison.Ordinal)) continue;

                var document = new XmlDocument();
                document.Load(Path.GetFullPath(assetPath));
                foreach (XmlElement package in document.GetElementsByTagName("androidPackage"))
                {
                    var spec = package.GetAttribute("spec");
                    if (spec.StartsWith(AdapterArtifact + ":", StringComparison.Ordinal)) return spec;
                }
            }
            return null;
        }
    }
}
