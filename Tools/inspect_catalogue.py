"""Structural interoperability audit; never imports or executes external modules."""
import hashlib, io, json, urllib.request, zipfile
SOURCE = "https://raw.githubusercontent.com/kas021/Synthetiq-Modules/main/repository.json"
def fetch(url, limit):
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent":"AniChill-Catalogue-Audit"}), timeout=30) as response:
        data = response.read(limit + 1)
        if len(data) > limit:
            raise ValueError("download exceeds limit")
        return data
index = json.loads(fetch(SOURCE, 8*1024*1024))
print("Index", index["name"], "entries", len(index["modules"]), flush=True)
for identity in ["synthetiq-anime-v1", "anipm-v1", "dw-live-v1"]:
    try:
        module = next(m for m in index["modules"] if m["moduleId"] == identity)
        url = module["packageUrl"]
        if not url.startswith("https://github.com/kas021/Synthetiq-Modules/releases/download/"):
            raise ValueError("unexpected package host")
        data = fetch(url, 12*1024*1024)
        if hashlib.sha256(data).hexdigest() != module["sha256"].lower():
            raise ValueError("digest mismatch")
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            names = archive.infolist()
            print(identity, "verified digest, entries", [(x.filename, x.file_size) for x in names[:25]], flush=True)
            for entry in names:
                if entry.filename.endswith(".json") and entry.file_size < 65536:
                    manifest = json.loads(archive.read(entry))
                    if isinstance(manifest, dict):
                        print("manifest keys", list(manifest), flush=True)
                        print("manifest structure", {k:manifest[k] for k in ["id","name","contentType","contractVersion","moduleVersion","moduleFamilyId","moduleIdentity","moduleIdentityNumber","releaseTrack","config"] if k in manifest}, flush=True)
    except Exception as ex:
        print(identity, "inspection failed:", type(ex).__name__, str(ex)[:160], flush=True)
