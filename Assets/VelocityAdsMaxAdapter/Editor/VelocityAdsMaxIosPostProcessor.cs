#if UNITY_IOS || UNITY_IPHONE
using System;
using System.Collections.Generic;
using System.IO;
using UnityEditor;
using UnityEditor.Build;
using UnityEditor.Build.Reporting;
using UnityEditor.iOS.Xcode;

namespace VelocityAds.MaxAdapter.Editor
{
    /// <summary>
    /// Checks the exported Xcode project and adds Velocity's ad network IDs to Info.plist.
    /// Every step is idempotent, because an "Append" build runs it again on the same project.
    /// </summary>
    internal sealed class VelocityAdsMaxIosPostProcessor : IPostprocessBuildWithReport
    {
        private const string AdapterPackageUrl = "github.com/velocityiodev/velocityads-ios-max-adapter";
        private const string LogPrefix = "[Velocity Ads MAX Adapter] ";

        // Runs after the External Dependency Manager has added Swift packages (order 35).
        public int callbackOrder => 100;

        public void OnPostprocessBuild(BuildReport report)
        {
            if (report.summary.platform != BuildTarget.iOS) return;

            var buildPath = report.summary.outputPath;
            CheckAdapterPackage(buildPath);
            AddAdNetworkIds(Path.Combine(buildPath, "Info.plist"));
        }

        private static void CheckAdapterPackage(string buildPath)
        {
            var projectText = File.ReadAllText(PBXProject.GetPBXProjectPath(buildPath));
            if (projectText.IndexOf(AdapterPackageUrl, StringComparison.OrdinalIgnoreCase) < 0)
            {
                throw new BuildFailedException(LogPrefix +
                    "The Xcode project does not reference the Velocity Ads MAX adapter's Swift package, so MAX cannot " +
                    "load Velocity ads. In Assets > External Dependency Manager > iOS Resolver > Settings, turn on Swift " +
                    "Package Manager Integration and Podfile Generation (the resolver reads Swift packages only when " +
                    "Podfile Generation is on or Cocoapods Integration is not None). Then check the Console for " +
                    "dependency resolution errors and build again.");
            }
        }

        private static void AddAdNetworkIds(string plistPath)
        {
            var plist = new PlistDocument();
            plist.ReadFromFile(plistPath);

            var added = AddAdAttributionKitIds(plist.root) + AddSkAdNetworkIds(plist.root);

            if (added > 0) plist.WriteToFile(plistPath);
        }

        private static int AddAdAttributionKitIds(PlistElementDict root)
        {
            var array = GetOrCreateArray(root, "AdNetworkIdentifiers");
            var existing = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var value in array.values)
            {
                if (value is PlistElementString id) existing.Add(id.value);
            }

            var added = 0;
            foreach (var id in VelocityAdsAdNetworkIds.AdAttributionKitIds)
            {
                if (!existing.Add(id)) continue;
                array.AddString(id);
                added++;
            }
            return added;
        }

        private static int AddSkAdNetworkIds(PlistElementDict root)
        {
            var array = GetOrCreateArray(root, "SKAdNetworkItems");
            var existing = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var value in array.values)
            {
                if (value is PlistElementDict item &&
                    item.values.TryGetValue("SKAdNetworkIdentifier", out var element) &&
                    element is PlistElementString id)
                {
                    existing.Add(id.value);
                }
            }

            var added = 0;
            foreach (var id in VelocityAdsAdNetworkIds.SkAdNetworkIds)
            {
                if (!existing.Add(id)) continue;
                array.AddDict().SetString("SKAdNetworkIdentifier", id);
                added++;
            }
            return added;
        }

        private static PlistElementArray GetOrCreateArray(PlistElementDict root, string key)
        {
            if (root.values.TryGetValue(key, out var element) && element is PlistElementArray array) return array;
            return root.CreateArray(key);
        }
    }
}
#endif
