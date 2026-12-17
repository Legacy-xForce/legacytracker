import assert from "node:assert/strict";
import { test } from "node:test";

import { profilePictureUrl } from "../src/services/profile-picture";

test("a picture URL is Legacy Auth's public endpoint for the account", () => {
  assert.equal(
    profilePictureUrl(
      "https://auth.legacy-group.tech",
      "01a15968-64aa-707d-8904-a6a408611289",
    ),
    "https://auth.legacy-group.tech/auth/profile-picture/01a15968-64aa-707d-8904-a6a408611289",
  );
});

test("a trailing slash on the issuer does not double up", () => {
  assert.equal(
    profilePictureUrl("https://auth.example/", "a"),
    "https://auth.example/auth/profile-picture/a",
  );
  assert.equal(
    profilePictureUrl("https://auth.example///", "a"),
    "https://auth.example/auth/profile-picture/a",
  );
});

test("the account id is escaped, so it stays one path segment", () => {
  assert.equal(
    profilePictureUrl("https://auth.example", "a/b c"),
    "https://auth.example/auth/profile-picture/a%2Fb%20c",
  );
});
