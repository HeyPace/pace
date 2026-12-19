import releaseInfo from "./release-info.json";

// The updater feed retains pre-transfer archives that GitHub no longer hosts.
// Only advertise downloads from the current release repository on the website.
export const websiteReleases = {
  ...releaseInfo,
  releases: releaseInfo.releases.filter(({ downloadURL }) =>
    downloadURL.startsWith(`${releaseInfo.releasesPageURL}/download/`),
  ),
};
