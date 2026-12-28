const fs = require("node:fs");

// gh api --paginate --slurp returns one array of associated PRs per page.
// Only the PR that landed this exact commit can authorize publication.
const pages = JSON.parse(fs.readFileSync(0, "utf8"));
const { GITHUB_REPOSITORY, GITHUB_REF_NAME, GITHUB_SHA } = process.env;
const publish = pages.flat().some(
  (pr) =>
    pr.merged_at &&
    pr.merge_commit_sha === GITHUB_SHA &&
    pr.base.ref === GITHUB_REF_NAME &&
    pr.base.repo.full_name === GITHUB_REPOSITORY &&
    pr.head.repo?.full_name === GITHUB_REPOSITORY &&
    // Matches release-plz's default prefix, including release-plz-har-main.
    pr.head.ref.startsWith("release-plz-"),
);

console.log(`publish=${publish}`);
