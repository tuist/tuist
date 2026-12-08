import assert from "node:assert/strict";
import test from "node:test";

import { carryCampaign } from "./campaign-links.mjs";

const landing = "https://tuist.dev/pricing?utm_source=chatgpt.com&utm_campaign=business-hub";

test("carries the campaign to same-site links, keeping their own query", () => {
  assert.equal(
    carryCampaign("/users/register?plan=pro", landing),
    "https://tuist.dev/users/register?plan=pro&utm_source=chatgpt.com&utm_campaign=business-hub",
  );
});

test("leaves links to other sites alone", () => {
  assert.equal(carryCampaign("https://github.com/tuist/tuist", landing), null);
});

test("does nothing on a page without a campaign", () => {
  assert.equal(carryCampaign("/users/register", "https://tuist.dev/pricing?plan=pro"), null);
});

test("keeps a link's own campaign", () => {
  assert.equal(carryCampaign("/blog?utm_source=newsletter", landing), null);
});

test("leaves jumps within the page alone", () => {
  assert.equal(carryCampaign("#faq", landing), null);
});

test("carries ref, the source shorthand", () => {
  assert.equal(
    carryCampaign("/cache", "https://tuist.dev/?ref=producthunt"),
    "https://tuist.dev/cache?ref=producthunt",
  );
});

test("tags a struo.run link as a cross-site referral from the page", () => {
  assert.equal(
    carryCampaign(
      "https://struo.run/docs/guide/getting-started#install",
      "https://tuist.dev/en/docs/guides/features/cache/struo",
    ),
    "https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=%2Fen%2Fdocs%2Fguides%2Ffeatures%2Fcache%2Fstruo#install",
  );
});

test("gives partner links the visit's campaign over a cross-site tag", () => {
  assert.equal(
    carryCampaign("https://cal.tuist.dev/team/tuist/tuist?overlayCalendar=true", landing),
    "https://cal.tuist.dev/team/tuist/tuist?overlayCalendar=true&utm_source=chatgpt.com&utm_campaign=business-hub",
  );
});

test("keeps a partner link's own campaign on a page without one", () => {
  assert.equal(
    carryCampaign("https://struo.run/?utm_campaign=cross-site&utm_content=footer", "https://tuist.dev/"),
    null,
  );
});

test("gives a hand-tagged partner link the visit's campaign instead of its own tags", () => {
  assert.equal(
    carryCampaign(
      "https://struo.run/docs?utm_source=tuist.dev&utm_campaign=cross-site&utm_content=footer#top",
      landing,
    ),
    "https://struo.run/docs?utm_source=chatgpt.com&utm_campaign=business-hub#top",
  );
});

test("tags partner links only on tuist.dev itself", () => {
  assert.equal(carryCampaign("https://struo.run/", "https://tuist.example.com/docs"), null);
  assert.equal(carryCampaign("https://struo.run/", "https://staging.tuist.dev/docs"), null);
});

test("does not hand a partner's own cross-site tag back to it", () => {
  const fromStruo =
    "https://tuist.dev/en/docs/x?utm_source=struo.run&utm_medium=referral&utm_campaign=cross-site&utm_content=footer";
  assert.equal(
    carryCampaign("https://struo.run/docs", fromStruo),
    "https://struo.run/docs?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=%2Fen%2Fdocs%2Fx",
  );
  assert.equal(
    carryCampaign("https://cal.tuist.dev/team/tuist/tuist", fromStruo),
    "https://cal.tuist.dev/team/tuist/tuist?utm_source=struo.run&utm_medium=referral&utm_campaign=cross-site&utm_content=footer",
  );
});

test("gives partner links a ref-only visit's source as utm_source", () => {
  assert.equal(
    carryCampaign(
      "https://cal.tuist.dev/team/tuist/tuist?utm_source=tuist.dev&utm_campaign=cross-site",
      "https://tuist.dev/?ref=hn",
    ),
    "https://cal.tuist.dev/team/tuist/tuist?utm_source=hn",
  );
});
