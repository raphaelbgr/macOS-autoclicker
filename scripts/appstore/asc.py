#!/usr/bin/env python3
"""App Store Connect release tooling for OCR AutoClicker (Mac App Store).

Python 3 stdlib only. Run through scripts/appstore/asc.sh.

  asc.py register-bundle   [--dry-run]
  asc.py app-status
  asc.py build-status      [version-or-build]
  asc.py metadata-status
  asc.py review-status
  asc.py push-metadata     <metadata.json> [--dry-run]
  asc.py upload-screenshots <dir>          [--dry-run]
  asc.py set-price         <usd>           [--dry-run]
  asc.py attach-build      <build-number>  [--dry-run]
  asc.py submit                            [--dry-run]
  asc.py price-status
  asc.py next-build-number                 (used by archive-upload.sh)

Every subcommand ends with exactly one verdict line (see docs/appstore/README.md).

Credentials: env ASC_KEY_ID / ASC_ISSUER_ID, else the KEY=VALUE file
~/.appstoreconnect/macos-autoclicker.env (override path with ASC_ENV_FILE).
The .p8 key stays in ~/.appstoreconnect/private_keys/ and is read by
`xcrun altool --generate-jwt`; this script never opens it and never prints a token.

Testing overrides (read-only checks against another app): ASC_BUNDLE_ID, ASC_PLATFORM.
Every endpoint and field used here was checked against
https://developer.apple.com/documentation/appstoreconnectapi (see README).
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from decimal import Decimal, InvalidOperation

API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = os.environ.get("ASC_BUNDLE_ID", "com.fastsoftware.mac-autoclicker")
APP_NAME = "OCR AutoClicker"
PLATFORM = os.environ.get("ASC_PLATFORM", "MAC_OS")
LOCALE = "en-US"
HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_ENV_FILE = os.path.expanduser("~/.appstoreconnect/macos-autoclicker.env")

# appStoreState values in which the version can still be edited / submitted.
EDITABLE_STATES = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED",
                   "METADATA_REJECTED", "INVALID_BINARY"}
# appStoreState values meaning the version has been handed to Apple.
SUBMITTED_STATES = {"WAITING_FOR_REVIEW", "IN_REVIEW", "PENDING_DEVELOPER_RELEASE",
                    "PENDING_APPLE_RELEASE", "PROCESSING_FOR_APP_STORE", "ACCEPTED",
                    "READY_FOR_SALE", "PREORDER_READY_FOR_SALE"}

DRY_RUN = False


class AscError(Exception):
    pass


# --------------------------------------------------------------------------- auth
def load_config():
    cfg = {"ASC_KEY_ID": os.environ.get("ASC_KEY_ID", ""),
           "ASC_ISSUER_ID": os.environ.get("ASC_ISSUER_ID", "")}
    path = os.environ.get("ASC_ENV_FILE", DEFAULT_ENV_FILE)
    if (not cfg["ASC_KEY_ID"] or not cfg["ASC_ISSUER_ID"]) and os.path.isfile(path):
        for line in open(path, encoding="utf-8"):  # parsed as text, never sourced
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            k, v = k.strip(), v.strip().strip('"').strip("'")
            if k in cfg and not cfg[k]:
                cfg[k] = v
    if not cfg["ASC_KEY_ID"] or not cfg["ASC_ISSUER_ID"]:
        raise AscError("ASC_KEY_ID / ASC_ISSUER_ID not set (env or %s)" % path)
    return cfg


_token = {"value": "", "minted": 0.0}


def mint_jwt(force=False):
    # Tokens last up to 20 minutes; re-mint after 15.
    if not force and _token["value"] and time.time() - _token["minted"] < 900:
        return _token["value"]
    cfg = load_config()
    out = subprocess.run(
        ["xcrun", "altool", "--generate-jwt", "--apiKey", cfg["ASC_KEY_ID"],
         "--apiIssuer", cfg["ASC_ISSUER_ID"]],
        capture_output=True, text=True, timeout=60)
    m = re.search(r"eyJ[\w-]+\.[\w-]+\.[\w-]+", out.stdout + out.stderr)
    if not m:
        raise AscError("could not mint an App Store Connect JWT (is AuthKey_<id>.p8 in "
                       "~/.appstoreconnect/private_keys/?)")
    _token["value"], _token["minted"] = m.group(0), time.time()
    return _token["value"]


# ------------------------------------------------------------------------ http
def _err_text(raw):
    try:
        errs = json.loads(raw).get("errors", [])
        return "; ".join("%s: %s" % (e.get("title", ""), e.get("detail", "")) for e in errs)[:700]
    except Exception:
        return raw[:300].decode(errors="replace") if isinstance(raw, bytes) else str(raw)[:300]


def api(method, path, body=None, params=None, ok404=False):
    """One JSON request to the ASC API. Non-GET is refused under --dry-run.
    Error text carries status + Apple's error titles only, never headers or tokens."""
    if DRY_RUN and method != "GET":
        raise AssertionError("mutating call reached api() under --dry-run: %s %s" % (method, path))
    url = path if path.startswith("http") else API + path
    if params:
        url += ("&" if "?" in url else "?") + urllib.parse.urlencode(params, safe="[],")
    data = json.dumps(body).encode() if body is not None else None
    for attempt in (0, 1):
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", "Bearer " + mint_jwt(force=attempt == 1))
        req.add_header("Accept", "application/json")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            raw = e.read()
            if e.code == 401 and attempt == 0:
                continue  # token expired: re-mint once
            if e.code == 404 and ok404:
                return None
            raise AscError("%s %s -> HTTP %d %s" % (method, urllib.parse.urlsplit(url).path,
                                                    e.code, _err_text(raw)))
        except urllib.error.URLError as e:
            raise AscError("%s %s -> network error %s" % (method, url.split("?")[0], e.reason))


def get_all(path, params=None):
    """GET a collection and follow links.next. Returns (data, included)."""
    data, included = [], []
    r = api("GET", path, params=params)
    while True:
        data += r.get("data", [])
        included += r.get("included", [])
        nxt = (r.get("links") or {}).get("next")
        if not nxt:
            return data, included
        r = api("GET", nxt)


def mutate(method, path, body, label):
    """Perform (or, under --dry-run, announce) one write. Returns the response, or a
    stand-in with id DRYRUN-* when nothing was sent."""
    if DRY_RUN:
        print("  DRY-RUN %-6s %s  (%s)" % (method, path, label))
        return {"data": {"id": "DRYRUN-" + label.replace(" ", "-"), "attributes": {}}}
    r = api(method, path, body)
    print("  %-6s %s  (%s) ok" % (method, path, label))
    return r or {}


def is_dry_id(x):
    return str(x).startswith("DRYRUN-")


def rel(rtype, rid):
    return {"data": {"type": rtype, "id": rid}}


# ------------------------------------------------------------------- lookups
def find_bundle():
    """Exact-match lookup: filter[identifier] is not exact-match, so compare client-side."""
    data, _ = get_all("/v1/bundleIds", {"filter[identifier]": BUNDLE_ID, "limit": 200})
    for b in data:
        if b["attributes"].get("identifier") == BUNDLE_ID:
            return b
    return None


def find_app():
    data, _ = get_all("/v1/apps", {"filter[bundleId]": BUNDLE_ID, "limit": 200})
    for a in data:
        if a["attributes"].get("bundleId") == BUNDLE_ID:
            return a
    return None


def need_app():
    a = find_app()
    if not a:
        raise AscError("no app record for %s (APP_RECORD_MISSING); create it on the ASC website" % BUNDLE_ID)
    return a


def versions(app_id):
    data, _ = get_all("/v1/apps/%s/appStoreVersions" % app_id,
                      {"filter[platform]": PLATFORM, "limit": 200})
    return sorted(data, key=lambda v: v["attributes"].get("createdDate") or "", reverse=True)


def editable_version(app_id):
    vs = versions(app_id)
    for v in vs:
        if v["attributes"].get("appStoreState") in EDITABLE_STATES:
            return v
    return None


def editable_appinfo(app_id):
    data, _ = get_all("/v1/apps/%s/appInfos" % app_id, {"limit": 20})
    if not data:
        return None
    pref = [a for a in data if a["attributes"].get("state") in EDITABLE_STATES]
    return (pref or data)[0]


def locs_by_locale(path):
    data, _ = get_all(path, {"limit": 200})
    return {x["attributes"]["locale"]: x for x in data}


# --------------------------------------------------------------- subcommands
def cmd_register_bundle(args):
    b = find_bundle()
    if b:
        a = b["attributes"]
        print("bundle id %s already registered: name=%r platform=%s" % (BUNDLE_ID, a.get("name"), a.get("platform")))
        if a.get("platform") not in (PLATFORM, "UNIVERSAL"):
            print("WARNING: platform is %s, expected %s; nothing changed" % (a.get("platform"), PLATFORM))
        return "BUNDLE_OK %s" % b["id"], True
    r = mutate("POST", "/v1/bundleIds", {"data": {"type": "bundleIds", "attributes": {
        "identifier": BUNDLE_ID, "name": APP_NAME, "platform": PLATFORM}}}, "register bundle id")
    bid = r["data"]["id"]
    if DRY_RUN:
        return "BUNDLE_DRY_RUN would register %s as %s" % (BUNDLE_ID, PLATFORM), True
    return "BUNDLE_OK %s" % bid, True


def cmd_app_status(args):
    print("docs: https://developer.apple.com/documentation/appstoreconnectapi/apps says: "
          "\"Don't use this API to create new apps; instead, create new apps on the App Store Connect website.\" "
          "(no POST /v1/apps exists; the docs data endpoint returns 404 for it)")
    b = find_bundle()
    if not b:
        return "APP_RECORD_MISSING bundle id %s not registered (run register-bundle)" % BUNDLE_ID, False
    a = find_app()
    if not a:
        return "APP_RECORD_MISSING bundle id registered (%s) but no app record; create it at https://appstoreconnect.apple.com/apps" % b["id"], False
    return "APP_RECORD_OK %s" % a["id"], True


def pick_build(app_id, want=None):
    params = {"filter[app]": app_id, "filter[preReleaseVersion.platform]": PLATFORM,
              "sort": "-uploadedDate", "limit": 50, "include": "preReleaseVersion"}
    data, included = get_all("/v1/builds", params)
    pre = {i["id"]: i["attributes"].get("version") for i in included if i["type"] == "preReleaseVersions"}
    rows = []
    for b in data:
        pid = ((b.get("relationships") or {}).get("preReleaseVersion") or {}).get("data") or {}
        rows.append((b, pre.get(pid.get("id"), "?")))
    if want:
        rows = [r for r in rows if r[0]["attributes"].get("version") == want or r[1] == want]
    return rows


def cmd_build_status(args):
    app = need_app()
    rows = pick_build(app["id"], args[0] if args else None)
    if not rows:
        return "BUILD_NONE", False
    b, marketing = rows[0]
    st = b["attributes"].get("processingState")
    label = "%s (%s)" % (marketing, b["attributes"].get("version"))
    if st == "VALID":
        return "BUILD_VALID %s" % label, True
    if st == "PROCESSING":
        return "BUILD_PROCESSING %s" % label, False
    return "BUILD_FAILED %s state=%s" % (label, st), False


# age-rating questionnaire attributes that may legitimately stay null
AGE_OPTIONAL = {"kidsAgeBand", "developerAgeRatingInfoUrl", "gracRatingClassificationNumber",
                "ageRatingOverride", "ageRatingOverrideV2", "koreaAgeRatingOverride"}


def cmd_metadata_status(args):
    app = need_app()
    aid = app["id"]
    missing, warn = [], []
    v = editable_version(aid)
    if not v:
        vs = versions(aid)
        if not vs:
            return "METADATA_MISSING appStoreVersion (none for %s)" % PLATFORM, False
        v = vs[0]
        warn.append("no editable version; checking %s %s" % (v["attributes"].get("versionString"),
                                                            v["attributes"].get("appStoreState")))
    vid, vattr = v["id"], v["attributes"]
    print("version %s %s" % (vattr.get("versionString"), vattr.get("appStoreState")))

    vloc = locs_by_locale("/v1/appStoreVersions/%s/appStoreVersionLocalizations" % vid).get(LOCALE)
    if not vloc:
        missing.append("version localization %s" % LOCALE)
    else:
        la = vloc["attributes"]
        for f in ("description", "keywords", "supportUrl"):
            if not la.get(f):
                missing.append("version.%s" % f)
        if not la.get("promotionalText"):
            warn.append("promotionalText empty (optional)")
        if not la.get("whatsNew") and len(versions(aid)) > 1:
            warn.append("whatsNew empty (required for an update)")

    info = editable_appinfo(aid)
    if not info:
        missing.append("appInfo")
    else:
        iloc = locs_by_locale("/v1/appInfos/%s/appInfoLocalizations" % info["id"]).get(LOCALE)
        if not iloc:
            missing.append("appInfo localization %s" % LOCALE)
        else:
            for f in ("name", "subtitle", "privacyPolicyUrl"):
                if not iloc["attributes"].get(f):
                    missing.append("appInfo.%s" % f)
        r = api("GET", "/v1/appInfos/%s" % info["id"], params={"include": "primaryCategory"})
        pc = (((r["data"].get("relationships") or {}).get("primaryCategory") or {}).get("data"))
        if not pc:
            missing.append("primaryCategory")
        age = api("GET", "/v1/appInfos/%s/ageRatingDeclaration" % info["id"], ok404=True)
        ad = ((age or {}).get("data") or {}).get("attributes") or {}
        nulls = sorted(k for k, val in ad.items() if val is None and k not in AGE_OPTIONAL)
        if not ad or nulls:
            missing.append("ageRatingDeclaration incomplete (%s)" % (", ".join(nulls) or "absent"))

    rd = api("GET", "/v1/appStoreVersions/%s/appStoreReviewDetail" % vid, ok404=True)
    ra = ((rd or {}).get("data") or {}).get("attributes") or {}
    for f in ("contactFirstName", "contactLastName", "contactEmail", "contactPhone", "notes"):
        if not ra.get(f):
            missing.append("reviewDetail.%s" % f)
    if ra.get("contactPhone") and "99999" in ra["contactPhone"]:
        warn.append("review contactPhone looks like a placeholder")

    shots = []
    if vloc:
        sets = api("GET", "/v1/appStoreVersionLocalizations/%s/appScreenshotSets" % vloc["id"])["data"]
        desk = [s for s in sets if s["attributes"].get("screenshotDisplayType") == "APP_DESKTOP"]
        if desk:
            shots, _ = get_all("/v1/appScreenshotSets/%s/appScreenshots" % desk[0]["id"])
    if not shots:
        missing.append("screenshots (APP_DESKTOP)")
    else:
        bad = [s for s in shots if (s["attributes"].get("assetDeliveryState") or {}).get("state") != "COMPLETE"]
        if bad:
            warn.append("%d screenshot(s) not COMPLETE yet" % len(bad))

    bld = api("GET", "/v1/appStoreVersions/%s/build" % vid, ok404=True)
    if not (bld or {}).get("data"):
        missing.append("build attached")

    sched = api("GET", "/v1/apps/%s/appPriceSchedule" % aid, ok404=True)
    sid = ((sched or {}).get("data") or {}).get("id")
    if not sid:
        missing.append("price schedule")
    else:
        mp = api("GET", "/v1/appPriceSchedules/%s/manualPrices" % sid, params={"limit": 1})
        if not mp.get("data"):
            missing.append("price schedule has no prices")

    # Extra blockers seen on the tvOS app (warnings only, not part of the verdict).
    if not vattr.get("copyright"):
        warn.append("version.copyright empty")
    if not app["attributes"].get("contentRightsDeclaration"):
        warn.append("app.contentRightsDeclaration unset")
    try:
        av = api("GET", "/v1/apps/%s/appAvailabilityV2" % aid, ok404=True)
        if not av:
            warn.append("app availability (territories) not set")
    except AscError as e:
        warn.append("availability check failed: %s" % e)
    warn.append("App Privacy questionnaire is not readable via the API: confirm it on the website")

    for w in warn:
        print("WARN %s" % w)
    if missing:
        return "METADATA_MISSING " + "; ".join(missing), False
    return "METADATA_OK", True


def cmd_review_status(args):
    app = need_app()
    vs = versions(app["id"])
    if not vs:
        return "NOT_SUBMITTED NO_VERSION", False
    st = vs[0]["attributes"].get("appStoreState")
    print("version %s" % vs[0]["attributes"].get("versionString"))
    if st in SUBMITTED_STATES:
        return "SUBMITTED %s" % st, True
    return "NOT_SUBMITTED %s" % st, False


# ---------------------------------------------------------- push-metadata
VERSION_LOC_FIELDS = {"description", "keywords", "promotionalText", "supportUrl", "marketingUrl", "whatsNew"}
INFO_LOC_FIELDS = {"name", "subtitle", "privacyPolicyUrl", "privacyPolicyText", "privacyChoicesUrl"}
REVIEW_FIELDS = {"contactFirstName", "contactLastName", "contactEmail", "contactPhone", "notes",
                 "demoAccountRequired", "demoAccountName", "demoAccountPassword"}
AGE_BOOL = {"advertising", "gambling", "healthOrWellnessTopics", "lootBox", "messagingAndChat",
            "parentalControls", "ageAssurance", "socialMedia", "socialMediaAgeRestricted",
            "sharedLocation", "datingAndRelationships", "unrestrictedWebAccess", "userGeneratedContent"}
AGE_ENUM = {"alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated", "gunsOrOtherWeapons",
            "medicalOrTreatmentInformation", "profanityOrCrudeHumor", "sexualContentGraphicAndNudity",
            "sexualContentOrNudity", "horrorOrFearThemes", "matureOrSuggestiveThemes",
            "violenceCartoonOrFantasy", "violenceRealisticProlongedGraphicOrSadistic", "violenceRealistic"}
AGE_ENUM_VALUES = {"NONE", "INFREQUENT_OR_MILD", "FREQUENT_OR_INTENSE", "INFREQUENT", "FREQUENT"}
AGE_OTHER = {"kidsAgeBand", "ageRatingOverride", "ageRatingOverrideV2", "koreaAgeRatingOverride",
             "gracRatingClassificationNumber", "developerAgeRatingInfoUrl"}
TOP_KEYS = {"versionString", "copyright", "releaseType", "usesIdfa", "contentRightsDeclaration",
            "primaryCategory", "secondaryCategory", "localizations", "ageRating", "reviewDetail"}


def validate_metadata(m):
    errs = []
    if not isinstance(m, dict):
        return ["top level must be an object"]
    for k in m:
        if k not in TOP_KEYS:
            errs.append("unknown key %r" % k)
    if not isinstance(m.get("versionString"), str) or not m.get("versionString"):
        errs.append("versionString must be a non-empty string")
    if m.get("releaseType") not in (None, "MANUAL", "AFTER_APPROVAL", "SCHEDULED"):
        errs.append("releaseType must be MANUAL, AFTER_APPROVAL or SCHEDULED")
    if m.get("contentRightsDeclaration") not in (None, "DOES_NOT_USE_THIRD_PARTY_CONTENT", "USES_THIRD_PARTY_CONTENT"):
        errs.append("contentRightsDeclaration invalid")
    locs = m.get("localizations")
    if not isinstance(locs, dict) or LOCALE not in locs:
        errs.append("localizations must be an object containing %s" % LOCALE)
    else:
        for loc, d in locs.items():
            for k, v in d.items():
                if k not in VERSION_LOC_FIELDS | INFO_LOC_FIELDS:
                    errs.append("localizations.%s: unknown field %r" % (loc, k))
                elif not isinstance(v, str):
                    errs.append("localizations.%s.%s must be a string" % (loc, k))
            if loc == LOCALE:
                for k in ("name", "description", "keywords", "supportUrl", "subtitle", "privacyPolicyUrl"):
                    if not d.get(k):
                        errs.append("localizations.%s.%s is required" % (loc, k))
    age = m.get("ageRating")
    if age is not None:
        if not isinstance(age, dict):
            errs.append("ageRating must be an object")
        else:
            for k, v in age.items():
                if k == "preset":
                    if v != "all-none":
                        errs.append("ageRating.preset must be 'all-none'")
                elif k in AGE_BOOL:
                    if not isinstance(v, bool):
                        errs.append("ageRating.%s must be boolean" % k)
                elif k in AGE_ENUM:
                    if v not in AGE_ENUM_VALUES:
                        errs.append("ageRating.%s must be one of %s" % (k, sorted(AGE_ENUM_VALUES)))
                elif k not in AGE_OTHER:
                    errs.append("ageRating: unknown field %r" % k)
    rd = m.get("reviewDetail")
    if rd is not None:
        if not isinstance(rd, dict):
            errs.append("reviewDetail must be an object")
        else:
            for k in rd:
                if k not in REVIEW_FIELDS:
                    errs.append("reviewDetail: unknown field %r" % k)
            if len((rd.get("notes") or "").encode("utf-8")) > 4000:
                errs.append("reviewDetail.notes exceeds 4000 bytes")
    return errs


def age_attributes(age):
    attrs = {}
    if age.get("preset") == "all-none":
        for k in AGE_ENUM:
            attrs[k] = "NONE"
        for k in AGE_BOOL:
            attrs[k] = False
    attrs.update({k: v for k, v in age.items() if k != "preset"})
    return attrs


def diff_attrs(current, wanted):
    return {k: v for k, v in wanted.items() if current.get(k) != v}


def cmd_push_metadata(args):
    if not args:
        raise AscError("usage: push-metadata <metadata.json>")
    try:
        m = json.load(open(args[0], encoding="utf-8"))
    except (OSError, ValueError) as e:
        raise AscError("cannot read %s: %s" % (args[0], e))
    errs = validate_metadata(m)
    if errs:
        for e in errs:
            print("INVALID %s" % e)
        return "PUSH_FAIL metadata.json invalid (%d problem(s))" % len(errs), False

    app = need_app()
    aid = app["id"]

    # 1. app-level: content rights
    cr = m.get("contentRightsDeclaration")
    if cr and app["attributes"].get("contentRightsDeclaration") != cr:
        mutate("PATCH", "/v1/apps/%s" % aid, {"data": {"type": "apps", "id": aid,
               "attributes": {"contentRightsDeclaration": cr}}}, "content rights")

    # 2. version (create or update)
    vs = versions(aid)
    ver = next((v for v in vs if v["attributes"].get("versionString") == m["versionString"]), None)
    if ver and ver["attributes"].get("appStoreState") not in EDITABLE_STATES:
        return "PUSH_FAIL version %s is %s and not editable" % (m["versionString"], ver["attributes"].get("appStoreState")), False
    v_attrs = {k: m[k] for k in ("copyright", "releaseType", "usesIdfa") if k in m}
    if not ver:
        other = next((v for v in vs if v["attributes"].get("appStoreState") in EDITABLE_STATES), None)
        if other:
            print("  renaming editable version %s -> %s" % (other["attributes"].get("versionString"), m["versionString"]))
            ver = other
            v_attrs["versionString"] = m["versionString"]
        else:
            r = mutate("POST", "/v1/appStoreVersions", {"data": {"type": "appStoreVersions",
                       "attributes": dict(v_attrs, platform=PLATFORM, versionString=m["versionString"]),
                       "relationships": {"app": rel("apps", aid)}}}, "create version")
            ver = r["data"]
            v_attrs = {}
    if not is_dry_id(ver["id"]):
        d = diff_attrs(ver.get("attributes", {}), v_attrs)
        if d:
            mutate("PATCH", "/v1/appStoreVersions/%s" % ver["id"], {"data": {"type": "appStoreVersions",
                   "id": ver["id"], "attributes": d}}, "update version")
        else:
            print("  version attributes unchanged")
    vid = ver["id"]

    # 3. appInfo: categories + localizations
    info = editable_appinfo(aid)
    if not info:
        raise AscError("no appInfo for app %s" % aid)
    iid = info["id"]
    if m.get("primaryCategory") or m.get("secondaryCategory"):
        cats, _ = get_all("/v1/appCategories", {"filter[platforms]": PLATFORM, "limit": 200})
        ids = {c["id"] for c in cats}
        r = api("GET", "/v1/appInfos/%s" % iid, params={"include": "primaryCategory,secondaryCategory"})
        cur = r["data"].get("relationships") or {}
        want = {}
        for key, jk in (("primaryCategory", "primaryCategory"), ("secondaryCategory", "secondaryCategory")):
            if m.get(jk):
                if m[jk] not in ids:
                    return "PUSH_FAIL unknown category %s; valid: %s" % (m[jk], ", ".join(sorted(ids))), False
                have = ((cur.get(key) or {}).get("data") or {}).get("id")
                if have != m[jk]:
                    want[key] = rel("appCategories", m[jk])
        if want:
            mutate("PATCH", "/v1/appInfos/%s" % iid, {"data": {"type": "appInfos", "id": iid,
                   "relationships": want}}, "categories")
        else:
            print("  categories unchanged")

    for loc, d in m["localizations"].items():
        iw = {k: v for k, v in d.items() if k in INFO_LOC_FIELDS}
        vw = {k: v for k, v in d.items() if k in VERSION_LOC_FIELDS}
        ilocs = locs_by_locale("/v1/appInfos/%s/appInfoLocalizations" % iid)
        if loc in ilocs:
            dd = diff_attrs(ilocs[loc]["attributes"], iw)
            if dd:
                mutate("PATCH", "/v1/appInfoLocalizations/%s" % ilocs[loc]["id"], {"data": {
                       "type": "appInfoLocalizations", "id": ilocs[loc]["id"], "attributes": dd}},
                       "appInfo localization %s" % loc)
            else:
                print("  appInfo localization %s unchanged" % loc)
        else:
            if "name" not in iw:
                return "PUSH_FAIL localizations.%s.name required to create the locale" % loc, False
            mutate("POST", "/v1/appInfoLocalizations", {"data": {"type": "appInfoLocalizations",
                   "attributes": dict(iw, locale=loc), "relationships": {"appInfo": rel("appInfos", iid)}}},
                   "create appInfo localization %s" % loc)
        # Creating an appInfo localization can make ASC create the version localization too:
        # re-read before deciding to POST (the reference tvOS tooling hit a 409 here).
        vlocs = {} if is_dry_id(vid) else locs_by_locale("/v1/appStoreVersions/%s/appStoreVersionLocalizations" % vid)
        if loc in vlocs:
            dd = diff_attrs(vlocs[loc]["attributes"], vw)
            if dd:
                mutate("PATCH", "/v1/appStoreVersionLocalizations/%s" % vlocs[loc]["id"], {"data": {
                       "type": "appStoreVersionLocalizations", "id": vlocs[loc]["id"], "attributes": dd}},
                       "version localization %s" % loc)
            else:
                print("  version localization %s unchanged" % loc)
        elif vw:
            mutate("POST", "/v1/appStoreVersionLocalizations", {"data": {"type": "appStoreVersionLocalizations",
                   "attributes": dict(vw, locale=loc),
                   "relationships": {"appStoreVersion": rel("appStoreVersions", vid)}}},
                   "create version localization %s" % loc)

    # 4. age rating
    if m.get("ageRating"):
        r = api("GET", "/v1/appInfos/%s/ageRatingDeclaration" % iid)
        decl = r["data"]
        dd = diff_attrs(decl["attributes"], age_attributes(m["ageRating"]))
        if dd:
            mutate("PATCH", "/v1/ageRatingDeclarations/%s" % decl["id"], {"data": {
                   "type": "ageRatingDeclarations", "id": decl["id"], "attributes": dd}}, "age rating")
        else:
            print("  age rating unchanged")

    # 5. review detail
    if m.get("reviewDetail"):
        cur = None if is_dry_id(vid) else api("GET", "/v1/appStoreVersions/%s/appStoreReviewDetail" % vid, ok404=True)
        cd = (cur or {}).get("data")
        if cd:
            dd = diff_attrs(cd["attributes"], m["reviewDetail"])
            if dd:
                mutate("PATCH", "/v1/appStoreReviewDetails/%s" % cd["id"], {"data": {
                       "type": "appStoreReviewDetails", "id": cd["id"], "attributes": dd}}, "review detail")
            else:
                print("  review detail unchanged")
        else:
            mutate("POST", "/v1/appStoreReviewDetails", {"data": {"type": "appStoreReviewDetails",
                   "attributes": m["reviewDetail"],
                   "relationships": {"appStoreVersion": rel("appStoreVersions", vid)}}}, "create review detail")

    if DRY_RUN:
        return "PUSH_DRY_RUN no changes sent", True
    return "PUSH_OK version=%s id=%s" % (m["versionString"], vid), True


# ------------------------------------------------------ upload-screenshots
def md5_file(p):
    h = hashlib.md5()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def put_part(op, blob):
    # Part uploads go to Apple's pre-signed URLs: send ONLY the headers Apple lists,
    # never the bearer token.
    req = urllib.request.Request(op["url"], data=blob[op["offset"]:op["offset"] + op["length"]],
                                 method=op["method"])
    for h in op.get("requestHeaders") or []:
        req.add_header(h["name"], h["value"])
    try:
        with urllib.request.urlopen(req, timeout=300):
            pass
    except urllib.error.HTTPError as e:
        raise AscError("part upload -> HTTP %d" % e.code)
    except urllib.error.URLError as e:
        raise AscError("part upload -> network error %s" % e.reason)


def cmd_upload_screenshots(args):
    if not args:
        raise AscError("usage: upload-screenshots <dir>")
    d = args[0]
    chk = subprocess.run([os.path.join(HERE, "check-screenshots.sh"), d], capture_output=True, text=True, timeout=120)
    verdict = (chk.stdout.strip().splitlines() or ["(no output)"])[-1]
    print(verdict)
    if not verdict.startswith("SHOTS_OK"):
        return "SCREENSHOTS_FAIL %s" % verdict, False
    files = sorted(f for f in os.listdir(d) if f.lower().endswith(".png"))
    paths = [os.path.join(d, f) for f in files]
    sums = [md5_file(p) for p in paths]

    app = need_app()
    ver = editable_version(app["id"])
    if not ver:
        return "SCREENSHOTS_FAIL no editable %s version (run push-metadata first)" % PLATFORM, False
    vloc = locs_by_locale("/v1/appStoreVersions/%s/appStoreVersionLocalizations" % ver["id"]).get(LOCALE)
    if not vloc:
        return "SCREENSHOTS_FAIL no %s version localization (run push-metadata first)" % LOCALE, False
    sets = api("GET", "/v1/appStoreVersionLocalizations/%s/appScreenshotSets" % vloc["id"])["data"]
    sset = next((s for s in sets if s["attributes"].get("screenshotDisplayType") == "APP_DESKTOP"), None)
    old = []
    if sset:
        old, _ = get_all("/v1/appScreenshotSets/%s/appScreenshots" % sset["id"])
        same = (len(old) == len(files) and all(
            o["attributes"].get("fileName") == f and o["attributes"].get("sourceFileChecksum") == s
            and (o["attributes"].get("assetDeliveryState") or {}).get("state") == "COMPLETE"
            for o, f, s in zip(old, files, sums)))
        if same:
            return "SCREENSHOTS_OK %d (unchanged)" % len(files), True
    if DRY_RUN:
        print("  DRY-RUN would delete %d existing and upload %d: %s" % (len(old), len(files), ", ".join(files)))
        return "SCREENSHOTS_DRY_RUN %d file(s)" % len(files), True

    if not sset:
        sset = mutate("POST", "/v1/appScreenshotSets", {"data": {"type": "appScreenshotSets",
                      "attributes": {"screenshotDisplayType": "APP_DESKTOP"},
                      "relationships": {"appStoreVersionLocalization": rel("appStoreVersionLocalizations", vloc["id"])}}},
                      "create APP_DESKTOP set")["data"]
    for o in old:
        mutate("DELETE", "/v1/appScreenshots/%s" % o["id"], None, "delete old screenshot")
    new_ids = []
    for f, p, s in zip(files, paths, sums):
        r = mutate("POST", "/v1/appScreenshots", {"data": {"type": "appScreenshots",
                   "attributes": {"fileName": f, "fileSize": os.path.getsize(p)},
                   "relationships": {"appScreenshotSet": rel("appScreenshotSets", sset["id"])}}}, "reserve " + f)
        sid = r["data"]["id"]
        blob = open(p, "rb").read()
        for op in r["data"]["attributes"]["uploadOperations"]:
            put_part(op, blob)
        mutate("PATCH", "/v1/appScreenshots/%s" % sid, {"data": {"type": "appScreenshots", "id": sid,
               "attributes": {"uploaded": True, "sourceFileChecksum": s}}}, "commit " + f)
        new_ids.append(sid)
    deadline = time.time() + 300
    pending = set(new_ids)
    while pending and time.time() < deadline:
        for sid in list(pending):
            st = api("GET", "/v1/appScreenshots/%s" % sid)["data"]["attributes"].get("assetDeliveryState") or {}
            if st.get("state") == "COMPLETE":
                pending.discard(sid)
            elif st.get("state") == "FAILED":
                return "SCREENSHOTS_FAIL delivery FAILED: %s" % json.dumps(st.get("errors"))[:300], False
        if pending:
            time.sleep(3)
    if pending:
        return "SCREENSHOTS_FAIL %d screenshot(s) not COMPLETE after 300s" % len(pending), False
    mutate("PATCH", "/v1/appScreenshotSets/%s/relationships/appScreenshots" % sset["id"],
           {"data": [{"type": "appScreenshots", "id": i} for i in new_ids]}, "order screenshots")
    return "SCREENSHOTS_OK %d" % len(new_ids), True


# ----------------------------------------------------------------- set-price
def cmd_set_price(args):
    if not args:
        raise AscError("usage: set-price <USD price>")
    try:
        target = Decimal(args[0])
    except InvalidOperation:
        raise AscError("price must be a number, e.g. 4.99")
    app = need_app()
    aid = app["id"]
    pts, _ = get_all("/v1/apps/%s/appPricePoints" % aid, {"filter[territory]": "USA", "limit": 200})
    def price_of(p):
        return Decimal(p["attributes"]["customerPrice"])
    exact = [p for p in pts if price_of(p) == target]
    if not exact:
        near = sorted(pts, key=lambda p: abs(price_of(p) - target))[:6]
        return "PRICE_FAIL no USA price point equals %s; nearest: %s" % (
            target, ", ".join(str(price_of(p)) for p in sorted(near, key=price_of))), False
    pt = exact[0]
    print("price point: USA customerPrice=%s proceeds=%s id=%s" % (
        pt["attributes"]["customerPrice"], pt["attributes"].get("proceeds"), pt["id"]))
    sched = api("GET", "/v1/apps/%s/appPriceSchedule" % aid, ok404=True)
    sid = ((sched or {}).get("data") or {}).get("id")
    if sid:
        mp, inc = get_all("/v1/appPriceSchedules/%s/manualPrices" % sid, {"include": "appPricePoint", "limit": 50})
        current = {((p.get("relationships") or {}).get("appPricePoint") or {}).get("data", {}).get("id")
                   for p in mp if not p["attributes"].get("endDate")}
        if pt["id"] in current:
            return "PRICE_OK %s USD pricePoint=%s (unchanged)" % (target, pt["id"]), True
    # Documented create: manualPrices + included inline appPrices with local ids; the other
    # territories are equalized automatically from the USA base territory.
    body = {"data": {"type": "appPriceSchedules", "relationships": {
                "app": rel("apps", aid), "baseTerritory": rel("territories", "USA"),
                "manualPrices": {"data": [{"type": "appPrices", "id": "${price-0}"}]}}},
            "included": [{"type": "appPrices", "id": "${price-0}",
                          "attributes": {"startDate": None},
                          "relationships": {"appPricePoint": rel("appPricePoints", pt["id"])}}]}
    mutate("POST", "/v1/appPriceSchedules", body, "set price %s USD" % target)
    if DRY_RUN:
        return "PRICE_DRY_RUN %s USD pricePoint=%s" % (target, pt["id"]), True
    return "PRICE_OK %s USD pricePoint=%s" % (target, pt["id"]), True


# -------------------------------------------------------------- attach-build
def cmd_attach_build(args):
    if not args:
        raise AscError("usage: attach-build <build-number>")
    app = need_app()
    ver = editable_version(app["id"])
    if not ver:
        return "ATTACH_FAIL no editable %s version" % PLATFORM, False
    rows = pick_build(app["id"], args[0])
    rows = [r for r in rows if r[0]["attributes"].get("version") == args[0]]
    if not rows:
        return "ATTACH_FAIL build %s not found for %s" % (args[0], PLATFORM), False
    b, marketing = rows[0]
    if b["attributes"].get("processingState") != "VALID":
        return "ATTACH_FAIL build %s state=%s (need VALID)" % (args[0], b["attributes"].get("processingState")), False
    cur = (api("GET", "/v1/appStoreVersions/%s/build" % ver["id"], ok404=True) or {}).get("data")
    if cur and cur["id"] == b["id"]:
        return "BUILD_ATTACHED %s (unchanged)" % args[0], True
    mutate("PATCH", "/v1/appStoreVersions/%s" % ver["id"], {"data": {"type": "appStoreVersions", "id": ver["id"],
           "relationships": {"build": rel("builds", b["id"])}}}, "attach build %s" % args[0])
    return ("BUILD_DRY_RUN would attach %s" if DRY_RUN else "BUILD_ATTACHED %s") % args[0], True


# -------------------------------------------------------------------- submit
def cmd_submit(args):
    app = need_app()
    aid = app["id"]
    ver = editable_version(aid)
    if not ver:
        vs = versions(aid)
        st = vs[0]["attributes"].get("appStoreState") if vs else "NO_VERSION"
        return "SUBMIT_FAIL no editable version (latest state %s)" % st, False
    verdict, ok = cmd_metadata_status([])
    print(verdict)
    if not ok:
        return "SUBMIT_FAIL metadata incomplete; nothing submitted", False
    subs, _ = get_all("/v1/apps/%s/reviewSubmissions" % aid, {"filter[platform]": PLATFORM,
                      "filter[state]": "READY_FOR_REVIEW", "limit": 50})
    if subs:
        sub = subs[0]
        print("  reusing open reviewSubmission %s" % sub["id"])
    else:
        sub = mutate("POST", "/v1/reviewSubmissions", {"data": {"type": "reviewSubmissions",
                     "attributes": {"platform": PLATFORM}, "relationships": {"app": rel("apps", aid)}}},
                     "create review submission")["data"]
    have = False
    if not is_dry_id(sub["id"]):
        items, _ = get_all("/v1/reviewSubmissions/%s/items" % sub["id"], {"include": "appStoreVersion", "limit": 50})
        have = any(((i.get("relationships") or {}).get("appStoreVersion") or {}).get("data", {}) and
                   i["relationships"]["appStoreVersion"]["data"].get("id") == ver["id"] for i in items)
    if not have:
        mutate("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems", "relationships": {
               "reviewSubmission": rel("reviewSubmissions", sub["id"]),
               "appStoreVersion": rel("appStoreVersions", ver["id"])}}}, "add version to submission")
    r = mutate("PATCH", "/v1/reviewSubmissions/%s" % sub["id"], {"data": {"type": "reviewSubmissions",
               "id": sub["id"], "attributes": {"submitted": True}}}, "submit")
    if DRY_RUN:
        return "SUBMIT_DRY_RUN would submit version %s" % ver["attributes"].get("versionString"), True
    st = (r.get("data") or {}).get("attributes", {}).get("state", "?")
    return "SUBMIT_OK %s %s" % (sub["id"], st), True


def cmd_price_status(args):
    """Read-only: base-territory price from the manual price schedule."""
    app = need_app()
    sched = api("GET", "/v1/apps/%s/appPriceSchedule" % app["id"], ok404=True)
    sid = ((sched or {}).get("data") or {}).get("id")
    if not sid:
        return "PRICE_MISSING no price schedule", False
    base = api("GET", "/v1/appPriceSchedules/%s/baseTerritory" % sid, ok404=True)
    terr = ((base or {}).get("data") or {}).get("id", "?")
    mp, inc = get_all("/v1/appPriceSchedules/%s/manualPrices" % sid, {"include": "appPricePoint", "limit": 50})
    pts = {i["id"]: i["attributes"].get("customerPrice") for i in inc if i["type"] == "appPricePoints"}
    for p in mp:
        if p["attributes"].get("endDate"):
            continue
        pid = (((p.get("relationships") or {}).get("appPricePoint") or {}).get("data") or {}).get("id")
        if pid in pts:
            print("base territory %s" % terr)
            return "PRICE_OK %s" % pts[pid], True
    return "PRICE_MISSING schedule %s has no current manual price" % sid, False


def cmd_next_build_number(args):
    """Highest numeric build number uploaded for this platform, plus one (1 if none)."""
    app = need_app()
    nums = [int(r[0]["attributes"]["version"]) for r in pick_build(app["id"])
            if str(r[0]["attributes"].get("version", "")).isdigit()]
    return "NEXT_BUILD %d" % (max(nums) + 1 if nums else 1), True


COMMANDS = {"price-status": cmd_price_status, "next-build-number": cmd_next_build_number, "register-bundle": cmd_register_bundle, "app-status": cmd_app_status,
            "build-status": cmd_build_status, "metadata-status": cmd_metadata_status,
            "review-status": cmd_review_status, "push-metadata": cmd_push_metadata,
            "upload-screenshots": cmd_upload_screenshots, "set-price": cmd_set_price,
            "attach-build": cmd_attach_build, "submit": cmd_submit}
MUTATING = {"register-bundle", "push-metadata", "upload-screenshots", "set-price", "attach-build", "submit"}


def main(argv):
    global DRY_RUN
    args = [a for a in argv[1:] if a != "--dry-run"]
    if len(args) != len(argv) - 1:
        DRY_RUN = True
    if not args or args[0] not in COMMANDS:
        print(__doc__)
        print("ASC_USAGE unknown or missing subcommand")
        return 2
    cmd = args[0]
    if DRY_RUN and cmd not in MUTATING:
        print("note: --dry-run has no effect on read-only %s" % cmd)
    try:
        verdict, ok = COMMANDS[cmd](args[1:])
    except AscError as e:
        print("ASC_ERROR %s" % e)
        return 1
    print(verdict)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
