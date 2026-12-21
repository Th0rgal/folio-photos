import FolioDesktop.State
/-!
# FolioDesktop.Rpc — Unix-socket CLI RPC bridge (`folio-photos-cli`) & pure Lean JSON parser

Speaks to `folio-photosd` via `folio-photos-cli <method> <params_json>` over
`$XDG_RUNTIME_DIR/folio-photosd.sock` with `0` `import Lean` overhead and `0` custom C FFI.
Falls back gracefully to `curatedDemoLibrary` when the daemon is offline or `--demo` is passed.
-/
namespace FolioDesktop

-- =============================================================================
-- Lightweight pure-Lean JSON parser & encoder (0 `import Lean`)
-- =============================================================================

inductive JsonVal where
  | null
  | bool (b : Bool)
  | num (raw : String)
  | str (s : String)
  | arr (items : List JsonVal)
  | obj (fields : List (String × JsonVal))
  deriving Repr, Inhabited

private def isWs (c : Char) : Bool :=
  c == ' ' || c == '\t' || c == '\n' || c == '\r'

private def hexVal (c : Char) : Option Nat :=
  if '0' ≤ c && c ≤ '9' then some (c.toNat - '0'.toNat)
  else if 'a' ≤ c && c ≤ 'f' then some (10 + c.toNat - 'a'.toNat)
  else if 'A' ≤ c && c ≤ 'F' then some (10 + c.toNat - 'A'.toNat)
  else none

private def skipWs (cs : Array Char) (pos : Nat) : Nat := Id.run do
  let mut i := pos
  while h : i < cs.size do
    if isWs cs[i] then i := i + 1
    else break
  return i

private def parseJsonString (cs : Array Char) (pos : Nat) : Option (String × Nat) := Id.run do
  if pos ≥ cs.size || cs[pos]! != '"' then return none
  let mut i := pos + 1
  let mut out : Array Char := #[]
  while i < cs.size do
    let c := cs[i]!
    if c == '"' then
      return some (String.ofList out.toList, i + 1)
    else if c == '\\' then
      if i + 1 ≥ cs.size then return none
      let esc := cs[i + 1]!
      match esc with
      | '"' => out := out.push '"'; i := i + 2
      | '\\' => out := out.push '\\'; i := i + 2
      | '/' => out := out.push '/'; i := i + 2
      | 'b' => out := out.push (Char.ofNat 8); i := i + 2
      | 'f' => out := out.push (Char.ofNat 12); i := i + 2
      | 'n' => out := out.push '\n'; i := i + 2
      | 'r' => out := out.push '\r'; i := i + 2
      | 't' => out := out.push '\t'; i := i + 2
      | 'u' =>
        if i + 5 ≥ cs.size then return none
        match hexVal cs[i + 2]!, hexVal cs[i + 3]!, hexVal cs[i + 4]!, hexVal cs[i + 5]! with
        | some d0, some d1, some d2, some d3 =>
          let code := d0 * 4096 + d1 * 256 + d2 * 16 + d3
          out := out.push (Char.ofNat code)
          i := i + 6
        | _, _, _, _ => return none
      | _ => out := out.push esc; i := i + 2
    else
      out := out.push c
      i := i + 1
  return none

private def parseJsonNumber (cs : Array Char) (pos : Nat) : Option (String × Nat) := Id.run do
  let mut i := pos
  if i < cs.size && cs[i]! == '-' then i := i + 1
  let digitStart := i
  while i < cs.size && cs[i]!.isDigit do i := i + 1
  if i == digitStart then return none
  if i < cs.size && cs[i]! == '.' then
    i := i + 1
    while i < cs.size && cs[i]!.isDigit do i := i + 1
  if i < cs.size && (cs[i]! == 'e' || cs[i]! == 'E') then
    i := i + 1
    if i < cs.size && (cs[i]! == '+' || cs[i]! == '-') then i := i + 1
    while i < cs.size && cs[i]!.isDigit do i := i + 1
  let slice := cs.extract pos i
  return some (String.ofList slice.toList, i)

private def matchKeyword (cs : Array Char) (pos : Nat) (kw : String) : Bool := Id.run do
  let kcs := kw.toList.toArray
  if pos + kcs.size > cs.size then return false
  for j in [0:kcs.size] do
    if cs[pos + j]! != kcs[j]! then return false
  return true

private def parseJsonAux (fuel : Nat) (cs : Array Char) (pos : Nat) : Option (JsonVal × Nat) :=
  match fuel with
  | 0 => none
  | fuel' + 1 =>
    let i := skipWs cs pos
    if i ≥ cs.size then none
    else
      let c := cs[i]!
      if c == '"' then
        (parseJsonString cs i).map fun (s, next) => (.str s, next)
      else if c == 't' && matchKeyword cs i "true" then
        some (.bool true, i + 4)
      else if c == 'f' && matchKeyword cs i "false" then
        some (.bool false, i + 5)
      else if c == 'n' && matchKeyword cs i "null" then
        some (.null, i + 4)
      else if c == '-' || c.isDigit then
        (parseJsonNumber cs i).map fun (s, next) => (.num s, next)
      else if c == '[' then
        let i1 := skipWs cs (i + 1)
        if i1 < cs.size && cs[i1]! == ']' then some (.arr [], i1 + 1)
        else
          let rec parseArr (f : Nat) (cur : Nat) (acc : Array JsonVal) : Option (JsonVal × Nat) :=
            match f with
            | 0 => none
            | f' + 1 =>
              match parseJsonAux fuel' cs cur with
              | none => none
              | some (v, afterV) =>
                let acc' := acc.push v
                let j := skipWs cs afterV
                if j ≥ cs.size then none
                else if cs[j]! == ']' then some (.arr acc'.toList, j + 1)
                else if cs[j]! == ',' then parseArr f' (j + 1) acc'
                else none
          parseArr (cs.size + 1) i1 #[]
      else if c == '{' then
        let i1 := skipWs cs (i + 1)
        if i1 < cs.size && cs[i1]! == '}' then some (.obj [], i1 + 1)
        else
          let rec parseObj (f : Nat) (cur : Nat) (acc : Array (String × JsonVal)) : Option (JsonVal × Nat) :=
            match f with
            | 0 => none
            | f' + 1 =>
              let kPos := skipWs cs cur
              match parseJsonString cs kPos with
              | none => none
              | some (key, afterK) =>
                let colonPos := skipWs cs afterK
                if colonPos ≥ cs.size || cs[colonPos]! != ':' then none
                else
                  match parseJsonAux fuel' cs (colonPos + 1) with
                  | none => none
                  | some (v, afterV) =>
                    let acc' := acc.push (key, v)
                    let j := skipWs cs afterV
                    if j ≥ cs.size then none
                    else if cs[j]! == '}' then some (.obj acc'.toList, j + 1)
                    else if cs[j]! == ',' then parseObj f' (j + 1) acc'
                    else none
          parseObj (cs.size + 1) i1 #[]
      else
        none

def parseJson (raw : String) : Option JsonVal :=
  let cs := raw.foldl (fun acc c => acc.push c) (Array.mkEmpty raw.utf8ByteSize)
  (parseJsonAux (cs.size + 32) cs 0).map (·.1)

namespace JsonVal

def getField (v : JsonVal) (key : String) : Option JsonVal :=
  match v with
  | .obj fields => (fields.find? (fun p => p.1 == key)).map (·.2)
  | _ => none

def asString (v : JsonVal) (default : String := "") : String :=
  match v with
  | .str s => s
  | _ => default

def asBool (v : JsonVal) (default : Bool := false) : Bool :=
  match v with
  | .bool b => b
  | _ => default

def asNat (v : JsonVal) (default : Nat := 0) : Nat :=
  match v with
  | .num raw =>
    let intPart := match raw.splitOn "." with | p :: _ => p | [] => raw
    intPart.toNat?.getD default
  | _ => default

def asInt (v : JsonVal) (default : Int := 0) : Int :=
  match v with
  | .num raw =>
    let intPart := match raw.splitOn "." with | p :: _ => p | [] => raw
    intPart.toInt?.getD default
  | _ => default

def asIntOpt (v : JsonVal) : Option Int :=
  match v with
  | .num raw =>
    let intPart := match raw.splitOn "." with | p :: _ => p | [] => raw
    intPart.toInt?
  | _ => none

/-- Parse a normalized float JSON number (like `0.1`, `0.8`, `1.0`) into milli-units (`0..1000`). -/
def asMilli (v : JsonVal) (default : Nat := 0) : Nat :=
  match v with
  | .num raw =>
    match raw.splitOn "." with
    | [whole] => (whole.toNat?.getD 0) * 1000
    | whole :: frac :: _ =>
      let w := whole.toNat?.getD 0
      let f3 := (frac ++ "000").take 3 |>.toString
      let f := f3.toNat?.getD 0
      w * 1000 + f
    | [] => default
  | _ => default

def asNumStr (v : JsonVal) : String :=
  match v with
  | .num raw => raw
  | .str s => s
  | _ => ""

def asList (v : JsonVal) : List JsonVal :=
  match v with
  | .arr xs => xs
  | _ => []

def getStr (v : JsonVal) (key : String) (default : String := "") : String :=
  (v.getField key).map (·.asString default) |>.getD default

def getBool (v : JsonVal) (key : String) (default : Bool := false) : Bool :=
  (v.getField key).map (·.asBool default) |>.getD default

def getNat (v : JsonVal) (key : String) (default : Nat := 0) : Nat :=
  (v.getField key).map (·.asNat default) |>.getD default

def getInt (v : JsonVal) (key : String) (default : Int := 0) : Int :=
  (v.getField key).map (·.asInt default) |>.getD default

end JsonVal

def jsonQuote (s : String) : String := Id.run do
  let mut out := "\""
  for c in s.toList do
    match c with
    | '"' => out := out ++ "\\\""
    | '\\' => out := out ++ "\\\\"
    | '\n' => out := out ++ "\\n"
    | '\r' => out := out ++ "\\r"
    | '\t' => out := out ++ "\\t"
    | _ => out := out.push c
  return out ++ "\""

def formatMilliJson (m : Nat) : String :=
  let whole := m / 1000
  let frac := m % 1000
  let d0 := frac / 100
  let d1 := (frac / 10) % 10
  let d2 := frac % 10
  s!"{whole}.{d0}{d1}{d2}"

def cropToJson : Option CropBox → String
  | none => "null"
  | some c =>
    if c.isFull then "null"
    else
      let cl := c.clamp
      s!"\{\"x\":{formatMilliJson cl.xM},\"y\":{formatMilliJson cl.yM},\"w\":{formatMilliJson cl.wM},\"h\":{formatMilliJson cl.hM}}"

def strListToJson (xs : List String) : String :=
  "[" ++ String.intercalate "," (xs.map jsonQuote) ++ "]"

-- =============================================================================
-- Daemon CLI process transport
-- =============================================================================

def daemonSocketPath : IO String := do
  match ← IO.getEnv "FOLIO_SOCKET" with
  | some p => if !p.isEmpty then return p
  | none => pure ()
  match ← IO.getEnv "XDG_RUNTIME_DIR" with
  | some dir => return s!"{dir}/folio-photosd.sock"
  | none => return "/tmp/folio-photosd.sock"

def resolveCliBin : IO String := do
  match ← IO.getEnv "FOLIO_PHOTOS_CLI" with
  | some p => if !p.isEmpty then return p
  | none => pure ()
  let devDebug := "/home/thomas/work/folio-photos/target/debug/folio-photos-cli"
  if ← System.FilePath.pathExists devDebug then return devDebug
  let devRelease := "/home/thomas/work/folio-photos/target/release/folio-photos-cli"
  if ← System.FilePath.pathExists devRelease then return devRelease
  return "folio-photos-cli"

private def runRpcRaw (method : String) (paramsJson : String := "{}") : IO (Except String JsonVal) := do
  let bin ← resolveCliBin
  try
    let out ← IO.Process.output { cmd := bin, args := #[method, paramsJson] }
    if out.exitCode != 0 then
      let err := out.stderr.trimAscii.toString
      let msg := if err.isEmpty then out.stdout.trimAscii.toString else err
      return .error (if msg.isEmpty then s!"{bin} exited {out.exitCode}" else msg)
    match parseJson out.stdout with
    | none => return .error "invalid JSON response from folio-photos-cli"
    | some root =>
      if root.getBool "ok" false then
        match root.getField "result" with
        | some res => return .ok res
        | none => return .ok .null
      else
        return .error (root.getStr "error" "RPC error")
  catch e =>
    return .error (toString e)

-- =============================================================================
-- Typed RPC payloads & parsers
-- =============================================================================

structure StatusResponse where
  online : Bool := false
  deviceId : String := ""
  hubUrl : String := ""
  b2Remote : String := ""
  turbojpeg : Bool := false
  stats : CatalogStats := {}
  cache : CacheStats := {}
  deriving Repr, Inhabited

structure ThumbReady where
  sha256 : String := ""
  thumbPath : String := ""
  thumbW : Nat := 0
  thumbH : Nat := 0
  deriving Repr, Inhabited

structure LibraryResponse where
  stats : CatalogStats := {}
  tags : List TagCount := []
  recipes : List RecipeCount := []
  months : List MonthSummary := []
  tiles : List PhotoTile := []
  deriving Repr, Inhabited

structure OpenFolderResponse where
  folderPath : String := ""
  selectedSha : String := ""
  library : LibraryResponse := {}
  deriving Repr, Inhabited

structure RenderPhotoResponse where
  sha256 : String := ""
  rgbaPath : String := ""
  width : Nat := 0
  height : Nat := 0
  streamUrl : String := ""
  asset : Option PhotoTile := none
  deriving Repr, Inhabited

structure ResolveVideoResponse where
  sha256 : String := ""
  ext : String := "mp4"
  videoPath : String := ""
  streamUrl : String := ""
  durationMs : Nat := 0
  width : Nat := 0
  height : Nat := 0
  deriving Repr, Inhabited

private def parseStats (v : JsonVal) : CatalogStats :=
  { totalAssets := v.getNat "total_assets" 0
    videos := v.getNat "videos" 0
    archivedB2 := v.getNat "archived_b2" 0
    favorites := v.getNat "favorites" 0
    pinnedFavorites := v.getNat "pinned_favorites" 0
    pinnedBytes := v.getNat "pinned_bytes" 0
    totalOps := v.getNat "total_ops" 0
    lastHlc := v.getStr "last_hlc" "" }

private def parseRecipeInfo (v : JsonVal) : Option FujiRecipeInfo :=
  match v with
  | .obj _ =>
    let film := v.getStr "film" ""
    if film.isEmpty then none
    else
      some
        { film := film
          dynamicRange := v.getStr "dynamic_range" ""
          highlightTone := (v.getField "highlight_tone").bind (·.asIntOpt)
          shadowTone := (v.getField "shadow_tone").bind (·.asIntOpt)
          color := (v.getField "color").bind (·.asIntOpt)
          sharpness := (v.getField "sharpness").bind (·.asIntOpt)
          grainEffect := v.getStr "grain_effect" "" }
  | _ => none

private def parseCrop (v : JsonVal) : Option CropBox :=
  match v with
  | .obj _ =>
    let xM := (v.getField "x").map (·.asMilli 0) |>.getD 0
    let yM := (v.getField "y").map (·.asMilli 0) |>.getD 0
    let wM := (v.getField "w").map (·.asMilli 1000) |>.getD 1000
    let hM := (v.getField "h").map (·.asMilli 1000) |>.getD 1000
    let box := CropBox.clamp { xM, yM, wM, hM }
    if box.isFull then none else some box
  | _ => none

/-- Parse a decimal JSON number string and round cleanly to at most 1 decimal place,
stripping trailing `.0` (fixes raw `f32` serialization like `6.400000095367432` -> `6.4`). -/
def formatCleanDecimal1 (raw : String) : String :=
  let s := raw.trimAscii.toString
  if s.isEmpty then ""
  else
    let neg := s.startsWith "-"
    let body := if neg then (s.drop 1).toString else s
    let parts := body.splitOn "."
    match parts with
    | [intPart] =>
      match intPart.toNat? with
      | some n => if neg && n > 0 then s!"-{n}" else toString n
      | none => s
    | intPart :: fracPart :: _ =>
      match intPart.toNat? with
      | none => s
      | some n =>
        let chars := fracPart.toList
        let d1 : Nat := match chars[0]? with
          | some c => if '0' ≤ c && c ≤ '9' then c.toNat - '0'.toNat else 0
          | none => 0
        let d2 : Nat := match chars[1]? with
          | some c => if '0' ≤ c && c ≤ '9' then c.toNat - '0'.toNat else 0
          | none => 0
        let roundUp : Nat := if Nat.ble 5 d2 then 1 else 0
        let tenths : Nat := n * 10 + d1 + roundUp
        let whole := tenths / 10
        let rem := tenths % 10
        let sign := if neg && tenths > 0 then "-" else ""
        if rem == 0 then s!"{sign}{whole}" else s!"{sign}{whole}.{rem}"
    | _ => s

/-- Parse a decimal degree string (e.g. `"-9.1394"`) into signed microdegrees (`-9139400`). -/
def parseMicroDegStr (raw : String) : Option Int :=
  let s := raw.trimAscii.toString
  if s.isEmpty then none
  else
    let neg := s.startsWith "-"
    let body := if neg then (s.drop 1).toString else s
    let parts := body.splitOn "."
    match parts with
    | [intPart] =>
      intPart.toNat?.map fun n =>
        let mag : Int := (n : Int) * 1000000
        if neg then -mag else mag
    | intPart :: fracPart :: _ =>
      intPart.toNat?.map fun n =>
        let digits := (fracPart.toList.take 6).filter (fun c => c >= '0' && c <= '9')
        let (fracVal, scale) := digits.foldl (init := (0, 1)) fun (acc, sc) c =>
          (acc * 10 + (c.toNat - '0'.toNat), sc * 10)
        let scaledFrac := (fracVal * 1000000) / scale
        let mag : Int := (n : Int) * 1000000 + (scaledFrac : Int)
        if neg then -mag else mag
    | _ => none

private def parseMicroDeg (v : Option JsonVal) : Option Int :=
  match v with
  | some (.num raw) => parseMicroDegStr raw
  | _ => none

private def formatFocalStr (v : Option JsonVal) : String :=
  match v with
  | some j =>
    let clean := formatCleanDecimal1 j.asNumStr
    if clean.isEmpty then "" else s!"{clean}mm"
  | none => ""

private def formatApertureStr (v : Option JsonVal) : String :=
  match v with
  | some j =>
    let clean := formatCleanDecimal1 j.asNumStr
    if clean.isEmpty then "" else s!"f/{clean}"
  | none => ""

private def parseAsset (v : JsonVal) (thumbPath : String := "") (thumbW thumbH : Nat := 0) : PhotoTile :=
  let tags := ((v.getField "tags").map (·.asList) |>.getD []).filterMap fun t =>
    let s := t.asString ""
    if s.isEmpty then none else some s
  let pinnedPath := v.getStr "pinned_local_path" ""
  let recipeOpt := (v.getField "recipe").bind parseRecipeInfo
  let recipeFilm :=
    let rf := v.getStr "recipe_film" ""
    if !rf.isEmpty then rf else recipeOpt.map (·.film) |>.getD ""
  let rotCw := (v.getNat "rotate_cw" 0) % 360
  let latM := parseMicroDeg (v.getField "gps_lat")
  let lonM := parseMicroDeg (v.getField "gps_lon")
  let locLabel := match latM, lonM with
    | some la, some lo => lookupPlaceName la lo
    | _, _ => ""
  let extStr := v.getStr "ext" "jpg"
  let rawKind := v.getStr "media_kind" ""
  let resolvedKind :=
    if rawKind.toLower == "video" || isVideoExt extStr then "video" else "photo"
  { sha256 := v.getStr "sha256" ""
    stem := v.getStr "stem" ""
    ext := extStr
    mediaKind := resolvedKind
    durationMs := v.getNat "duration_ms" 0
    source := v.getStr "source" "local"
    b2OriginalKey := v.getStr "b2_original_key" ""
    localPath := v.getStr "local_path" ""
    sizeBytes := v.getNat "size_bytes" 0
    widthPx := v.getNat "width" 0
    heightPx := v.getNat "height" 0
    capturedAt := v.getInt "captured_at" 0
    monthKey := let mk := v.getStr "month_key" "2026-11"; if mk.isEmpty then "2026-11" else mk
    cameraMake := v.getStr "camera_make" ""
    cameraModel := v.getStr "camera_model" ""
    focalLength := formatFocalStr (v.getField "focal_length_mm")
    aperture := formatApertureStr (v.getField "aperture")
    shutter := v.getStr "shutter" ""
    iso := v.getNat "iso" 0
    gpsLatMicro := latM
    gpsLonMicro := lonM
    locationLabel := locLabel
    recipeFilm := recipeFilm
    recipe := recipeOpt
    hasRawPair := v.getBool "has_raw_pair" false
    archivedB2 := v.getBool "archived_b2" false
    favorite := v.getBool "favorite" false
    pinnedOffline := !pinnedPath.isEmpty || v.getBool "pin_original" false
    rotateCw := rotCw
    crop := (v.getField "crop").bind parseCrop
    tags := tags
    thumbPath := thumbPath
    thumbW := thumbW
    thumbH := thumbH
    thumbRotateCw := rotCw }

def parseCacheStats (v : JsonVal) : CacheStats :=
  { tier0Count := v.getNat "tier0_count" 0
    tier0Bytes := v.getNat "tier0_bytes" 0
    tier1Count := v.getNat "tier1_count" 0
    tier1Bytes := v.getNat "tier1_bytes" 0
    origBytes := v.getNat "orig_bytes" 0
    rgbaCount := v.getNat "rgba_count" 0
    rgbaBytes := v.getNat "rgba_bytes" 0
    maxRgbaBytes := v.getNat "max_rgba_bytes" (1024 * 1024 * 1024)
    maxOrigBytes := v.getNat "max_orig_bytes" (2048 * 1024 * 1024) }

def fetchStatus : IO (Except String StatusResponse) := do
  match ← runRpcRaw "status" "{}" with
  | .error e => return .error e
  | .ok res =>
    let stats := (res.getField "stats").map parseStats |>.getD {}
    let cache := (res.getField "cache").map parseCacheStats |>.getD {}
    return .ok
      { online := res.getBool "online" true
        deviceId := res.getStr "device_id" "folio-desktop"
        hubUrl := res.getStr "hub_url" ""
        b2Remote := res.getStr "b2_remote" ""
        turbojpeg := res.getBool "turbojpeg" false
        stats := stats
        cache := cache }

def rpcRenderThumbs (shas : List String) (thumbEdge : Nat := 320) : IO (Except String (List ThumbReady)) := do
  if shas.isEmpty then return .ok []
  let params := s!"\{\"shas\":{strListToJson shas},\"thumb_edge\":{thumbEdge}}"
  match ← runRpcRaw "render_thumbs" params with
  | .error e => return .error e
  | .ok res =>
    let items := ((res.getField "thumbs").map (·.asList) |>.getD []).filterMap fun tv =>
      let sha := tv.getStr "sha256" ""
      let tp := tv.getStr "thumb_path" ""
      let tw := tv.getNat "thumb_w" 0
      let th := tv.getNat "thumb_h" 0
      if sha.isEmpty || tp.isEmpty || tw == 0 || th == 0 then none
      else some { sha256 := sha, thumbPath := tp, thumbW := tw, thumbH := th }
    return .ok items

def rpcClearCache : IO (Except String CacheStats) := do
  match ← runRpcRaw "clear_cache" "{}" with
  | .error e => return .error e
  | .ok res =>
    return .ok ((res.getField "cache").map parseCacheStats |>.getD {})

def rpcWarmThumbs (limit : Nat := 500) (thumbEdge : Nat := 320) : IO (Except String Nat) := do
  let params := s!"\{\"limit\":{limit},\"thumb_edge\":{thumbEdge}}"
  match ← runRpcRaw "warm_thumbs" params with
  | .error e => return .error e
  | .ok res => return .ok (res.getNat "queued" 0)

def fetchLibrary (source : SourceFilter := .all) (favoritesOnly : Bool := false)
    (tag recipe search : String := "") (limit : Nat := 200) (thumbEdge : Nat := 320) :
    IO (Except String LibraryResponse) := do
  let favStr := if favoritesOnly then "true" else "false"
  let params :=
    s!"\{\"source\":{jsonQuote source.toRpcString},\"favorites_only\":{favStr},\"tag\":{jsonQuote tag},\"recipe\":{jsonQuote recipe},\"search\":{jsonQuote search},\"limit\":{limit},\"thumb_edge\":{thumbEdge}}"
  match ← runRpcRaw "library" params with
  | .error e => return .error e
  | .ok res =>
    let stats := (res.getField "stats").map parseStats |>.getD {}
    let tags := ((res.getField "tags").map (·.asList) |>.getD []).filterMap fun tv =>
      let t := tv.getStr "tag" ""
      if t.isEmpty then none else some { tag := t, count := tv.getNat "count" 0 }
    let recipes := ((res.getField "recipes").map (·.asList) |>.getD []).filterMap fun rv =>
      let f := rv.getStr "film" ""
      if f.isEmpty then none else some { film := f, count := rv.getNat "count" 0 }
    let months := ((res.getField "months").map (·.asList) |>.getD []).filterMap fun mv =>
      let mk := mv.getStr "month_key" ""
      if mk.isEmpty then none else some { monthKey := mk, count := mv.getNat "count" 0 }
    let tiles := ((res.getField "tiles").map (·.asList) |>.getD []).filterMap fun entry =>
      match entry.getField "asset" with
      | none => none
      | some av =>
        let tp := entry.getStr "thumb_path" ""
        let tw := entry.getNat "thumb_w" 0
        let th := entry.getNat "thumb_h" 0
        some (parseAsset av tp tw th)
    return .ok { stats, tags, recipes, months, tiles }

def fetchFolder (path : String) (thumbEdge : Nat := 320) :
    IO (Except String OpenFolderResponse) := do
  let params := s!"\{\"path\":{jsonQuote path},\"thumb_edge\":{thumbEdge}}"
  match ← runRpcRaw "open_folder" params with
  | .error e => return .error e
  | .ok res =>
    let stats := (res.getField "stats").map parseStats |>.getD {}
    let tiles := ((res.getField "tiles").map (·.asList) |>.getD []).filterMap fun entry =>
      match entry.getField "asset" with
      | none => none
      | some av =>
        let tp := entry.getStr "thumb_path" ""
        let tw := entry.getNat "thumb_w" 0
        let th := entry.getNat "thumb_h" 0
        some (parseAsset av tp tw th)
    return .ok
      { folderPath := res.getStr "folder_path" path
        selectedSha := res.getStr "selected_sha" ""
        library := { stats, tags := [], recipes := [], months := [], tiles } }

def renderPhoto (sha : String) (maxEdge : Nat := 2048) (prefetch : List String := []) :
    IO (Except String RenderPhotoResponse) := do
  let params :=
    s!"\{\"sha\":{jsonQuote sha},\"max_edge\":{maxEdge},\"prefetch\":{strListToJson prefetch}}"
  match ← runRpcRaw "render_photo" params with
  | .error e => return .error e
  | .ok res =>
    let asset := (res.getField "asset").map (parseAsset ·)
    return .ok
      { sha256 := res.getStr "sha256" sha
        rgbaPath := res.getStr "rgba_path" ""
        width := res.getNat "width" 0
        height := res.getNat "height" 0
        streamUrl := res.getStr "stream_url" ""
        asset := asset }

def rpcResolveVideo (sha : String) : IO (Except String ResolveVideoResponse) := do
  let params := s!"\{\"sha\":{jsonQuote sha}}"
  match ← runRpcRaw "resolve_video" params with
  | .error e => return .error e
  | .ok res =>
    return .ok
      { sha256 := res.getStr "sha256" sha
        ext := res.getStr "ext" "mp4"
        videoPath := res.getStr "video_path" ""
        streamUrl := res.getStr "stream_url" ""
        durationMs := res.getNat "duration_ms" 0
        width := res.getNat "width" 0
        height := res.getNat "height" 0 }

def rpcToggleFavorite (sha : String) : IO (Except String Bool) := do
  let params := s!"\{\"sha\":{jsonQuote sha}}"
  match ← runRpcRaw "toggle_favorite" params with
  | .error e => return .error e
  | .ok res => return .ok (res.getBool "favorite" false)

def rpcSetEdit (sha : String) (rotateCw : Nat) (crop : Option CropBox) : IO (Except String Unit) := do
  let params :=
    s!"\{\"sha\":{jsonQuote sha},\"rotate_cw\":{rotateCw % 360},\"crop\":{cropToJson crop}}"
  match ← runRpcRaw "set_edit" params with
  | .error e => return .error e
  | .ok _ => return .ok ()

def rpcAddTag (sha : String) (tag : String) : IO (Except String Unit) := do
  let params := s!"\{\"sha\":{jsonQuote sha},\"tag\":{jsonQuote tag}}"
  match ← runRpcRaw "add_tag" params with
  | .error e => return .error e
  | .ok _ => return .ok ()

def rpcCopyToClipboard (sha : String) : IO (Except String Nat) := do
  let params := s!"\{\"sha\":{jsonQuote sha}}"
  match ← runRpcRaw "copy_to_clipboard" params with
  | .error e => return .error e
  | .ok res => return .ok (res.getNat "copied_bytes" 0)

def rpcSetHidden (sha : String) (hidden : Bool := true) : IO (Except String Bool) := do
  let params := s!"\{\"sha\":{jsonQuote sha},\"hidden\":{if hidden then "true" else "false"}}"
  match ← runRpcRaw "set_hidden" params with
  | .error e => return .error e
  | .ok _ => return .ok hidden

private def fileExists (path : String) : IO Bool := do
  if path.isEmpty then return false
  try
    return (← System.FilePath.pathExists ⟨path⟩)
  catch _ =>
    return false

private def parentDirOf (path : String) : String :=
  let p : System.FilePath := ⟨path⟩
  match p.parent with
  | some d => d.toString
  | none => "."

private def homeDir : IO String := do
  return (← IO.getEnv "HOME").getD "/home/thomas"

private def hubBaseUrl : IO String := do
  match ← IO.getEnv "FOLIO_HUB_URL" with
  | some u =>
    let clean := u.trimAscii.toString
    if clean.isEmpty then return "http://10.88.50.30:8742" else return clean
  | none => return "http://10.88.50.30:8742"

def exportPhotoToPath (tile : PhotoTile) (destPath : String) : IO (Except String String) := do
  let params := s!"\{\"sha\":{jsonQuote tile.sha256},\"dest_path\":{jsonQuote destPath}}"
  match ← runRpcRaw "export_photo" params with
  | .ok _ => return .ok destPath
  | .error _ =>
    -- Fallback if running an older daemon binary: copy localPath or fetch from hub directly
    if (← fileExists tile.localPath) then
      let out ← IO.Process.output { cmd := "cp", args := #["-f", tile.localPath, destPath] }
      if out.exitCode == 0 then return .ok destPath
      else return .error s!"cp failed: {out.stderr.trimAscii}"
    let base ← hubBaseUrl
    let origUrl := s!"{base}/v1/original/{tile.sha256}"
    let out1 ← IO.Process.output { cmd := "curl", args := #["-fsSL", "--max-time", "30", "-o", destPath, origUrl] }
    if out1.exitCode == 0 then return .ok destPath
    let t1Url := s!"{base}/v1/deriv/t1/{tile.sha256}"
    let out2 ← IO.Process.output { cmd := "curl", args := #["-fsSL", "--max-time", "20", "-o", destPath, t1Url] }
    if out2.exitCode == 0 then return .ok destPath
    return .error "Photo file unavailable locally or from hub"

def openInFolder (tile : PhotoTile) : IO (Except String String) := do
  let targetPath ←
    if (← fileExists tile.localPath) then
      pure tile.localPath
    else
      let home ← homeDir
      let expDir := s!"{home}/Pictures/Folio Exports"
      let _ ← IO.Process.output { cmd := "mkdir", args := #["-p", expDir] }
      let ext := if tile.ext.isEmpty then "jpg" else tile.ext
      let dest := s!"{expDir}/{tile.stem}.{ext}"
      match ← exportPhotoToPath tile dest with
      | .ok p => pure p
      | .error e => return .error e
  -- Try standard FreeDesktop ShowItems D-Bus call first (highlights the exact file)
  let fileUri := s!"file://{targetPath}"
  let dbusRes ← IO.Process.output {
    cmd := "dbus-send"
    args := #[
      "--session", "--dest=org.freedesktop.FileManager1", "--type=method_call",
      "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1.ShowItems",
      s!"array:string:{fileUri}", "string:"
    ]
  }
  if dbusRes.exitCode == 0 then
    return .ok s!"Opened {tile.stem} in folder"
  -- Fallback to xdg-open on parent directory
  let dir := parentDirOf targetPath
  let _ ← IO.Process.spawn { cmd := "xdg-open", args := #[dir] }
  return .ok s!"Opened folder {dir}"

def savePhotoAs (tile : PhotoTile) : IO (Except String String) := do
  let ext := if tile.ext.isEmpty then (if tile.isVideo then "mp4" else "jpg") else tile.ext
  let defaultName := s!"{tile.stem}.{ext}"
  -- 1. Non-blocking XDG Desktop Portal (`org.freedesktop.portal.FileChooser.SaveFile` -> Flea) via daemon RPC!
  let portalParams := s!"\{\"sha\":{jsonQuote tile.sha256},\"default_name\":{jsonQuote defaultName}}"
  match ← runRpcRaw "save_media_portal" portalParams with
  | .ok res =>
    if res.getBool "cancelled" false then
      return .ok "Save cancelled"
    let savedPath := res.getStr "path" ""
    if !savedPath.isEmpty then
      return .ok s!"Saved to {savedPath}"
  | .error _ => pure ()
  -- 2. Offline / older daemon fallback
  let home ← homeDir
  let defaultDest := s!"{home}/Downloads/{defaultName}"
  let chosen ← do
    try
      let z ← IO.Process.output {
        cmd := "zenity"
        args := #[
          "--file-selection", "--save", "--confirm-overwrite",
          s!"--title=Save {defaultName}",
          s!"--filename={defaultDest}"
        ]
      }
      if z.exitCode == 0 then
        let p := z.stdout.trimAscii.toString
        if p.isEmpty then pure none else pure (some p)
      else
        return .ok "Save cancelled"
    catch _ =>
      let _ ← IO.Process.output { cmd := "mkdir", args := #["-p", s!"{home}/Downloads"] }
      pure (some defaultDest)
  match chosen with
  | none => return .ok "Save cancelled"
  | some dest =>
    match ← exportPhotoToPath tile dest with
    | .ok p => return .ok s!"Saved to {p}"
    | .error e => return .error e

def openVideoExternal (tile : PhotoTile) : IO (Except String String) := do
  let target ←
    if (← fileExists tile.localPath) then
      pure (some tile.localPath)
    else
      match ← rpcResolveVideo tile.sha256 with
      | .ok r =>
        if !r.videoPath.isEmpty then pure (some r.videoPath)
        else if !r.streamUrl.isEmpty then pure (some r.streamUrl)
        else pure none
      | .error _ => pure none
  match target with
  | some p =>
    try
      let _ ← IO.Process.spawn { cmd := "xdg-open", args := #[p], stdin := .null, stdout := .null, stderr := .null }
      return .ok s!"Opened {tile.stem} in video player"
    catch e =>
      return .error s!"xdg-open failed: {e}"
  | none =>
    return .error "Video file unavailable locally or on hub"

def copyTextToClipboard (txt : String) : IO (Except String String) := do
  try
    let child ← IO.Process.spawn {
      cmd := "wl-copy"
      args := #[]
      stdin := .piped
    }
    child.stdin.putStr txt
    child.stdin.flush
    let (_, child) ← child.takeStdin
    let _ ← child.wait
    return .ok "Copied to clipboard"
  catch e =>
    return .error s!"wl-copy failed: {e}"

private def sanitizeShareStem (s : String) : String :=
  let mapped := s.toList.map fun c =>
    if c.isAlphanum || c == '_' || c == '-' || c == '.' then c else '_'
  let out := String.ofList mapped
  if out.isEmpty then "folio_media" else out

/-- Stage one or more selected photos/videos as shareable local files and publish them to the
Wayland clipboard as RFC 2483 `text/uri-list` (`wl-copy --type text/uri-list`) so they can be
pasted directly into Relay, Telegram, Slack, browsers, or file managers. -/
def shareMediaTiles (tiles : List PhotoTile) : IO (Except String String) := do
  if tiles.isEmpty then
    return .error "No media selected to share"
  let runtimeDir := (← IO.getEnv "XDG_RUNTIME_DIR").getD "/tmp"
  let shareDir := s!"{runtimeDir}/folio-share"
  let mut stagedPaths : Array String := #[]
  for tile in tiles do
    if !tile.hasEdits && (← fileExists tile.localPath) then
      stagedPaths := stagedPaths.push tile.localPath
    else
      let _ ← IO.Process.output { cmd := "mkdir", args := #["-p", shareDir] }
      let ext := if tile.ext.isEmpty then (if tile.isVideo then "mp4" else "jpg") else tile.ext
      let safeStem := sanitizeShareStem tile.stem
      let shortSha := (tile.sha256.take 8).toString
      let dest := s!"{shareDir}/{safeStem}_{shortSha}.{ext}"
      match ← exportPhotoToPath tile dest with
      | .ok p => stagedPaths := stagedPaths.push p
      | .error _ =>
        if (← fileExists tile.localPath) then
          stagedPaths := stagedPaths.push tile.localPath
  if stagedPaths.isEmpty then
    return .error "Selected media unavailable locally or from hub"
  let uriList := formatFileUriList stagedPaths.toList
  try
    let child ← IO.Process.spawn {
      cmd := "wl-copy"
      args := #["--type", "text/uri-list"]
      stdin := .piped
    }
    child.stdin.putStr uriList
    child.stdin.flush
    let (_, child) ← child.takeStdin
    let _ ← child.wait
    let n := stagedPaths.size
    let noun := if n == 1 then "item" else "items"
    return .ok s!"Ready to share {n} {noun} — paste into any app"
  catch e =>
    return .error s!"Share clipboard failed: {e}"

def rpcSyncNow : IO (Except String String) := do
  match ← runRpcRaw "sync_now" "{}" with
  | .error e => return .error e
  | .ok res =>
    let pushed := res.getNat "ops_pushed" 0
    let pulled := res.getNat "ops_pulled" 0
    return .ok s!"Synced · {pushed}↑ {pulled}↓ ops"

def folioUiPidPath : IO System.FilePath := do
  let runtimeDir := (← IO.getEnv "XDG_RUNTIME_DIR").getD "/tmp"
  return s!"{runtimeDir}/folio-photos-ui.pid"

def folioUiCmdPath : IO System.FilePath := do
  let runtimeDir := (← IO.getEnv "XDG_RUNTIME_DIR").getD "/tmp"
  return s!"{runtimeDir}/folio-photos-ui.cmd"

/-- Best-effort window focus via Hyprland `hyprctl` (silently ignored on other compositors). -/
def focusWindowClass (cls : String) : IO Bool := do
  try
    let out ← IO.Process.output { cmd := "hyprctl", args := #["dispatch", "focuswindow", s!"class:^{cls}$"] }
    return out.exitCode == 0 && !(out.stdout.splitOn "No such window").length > 1
  catch _ =>
    return false

/-- Check if another `folio-photos-desktop` process is already running; if so, forward a deep-link
    command (`fuji\t<stem>`) to `$XDG_RUNTIME_DIR/folio-photos-ui.cmd`, focus its window, and return `true`. -/
def tryForwardDeepLinkToRunningFolio (fujiFilter : Bool) (openStem : Option String) : IO Bool := do
  let pidPath ← folioUiPidPath
  if !(← pidPath.pathExists) then return false
  try
    let rawPid := (← IO.FS.readFile pidPath).trimAscii.toString
    if rawPid.isEmpty then return false
    let alive ← IO.Process.output { cmd := "kill", args := #["-0", rawPid] }
    if alive.exitCode != 0 then return false
    let cmdPath ← folioUiCmdPath
    let line := s!"{if fujiFilter then "fuji" else "all"}\t{openStem.getD ""}\n"
    IO.FS.writeFile cmdPath line
    let _ ← focusWindowClass "folio-photos"
    return true
  catch _ =>
    return false

/-- Focus an already-running Fuji Bridge Desktop window or spawn `fuji-bridge-desktop`. -/
def openFujiBridge : IO (Except String String) := do
  if (← focusWindowClass "fuji-bridge") then
    return .ok "Switched to Fuji Bridge"
  try
    let _ ← IO.Process.spawn { cmd := "fuji-bridge-desktop", args := #[] }
    return .ok "Launched Fuji Bridge"
  catch e =>
    return .error s!"Could not launch fuji-bridge-desktop: {e}"

-- =============================================================================
-- Curated offline demo library (when daemon is offline or `--demo` is passed)
-- =============================================================================

def curatedDemoTiles : List PhotoTile :=
  [ { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890001"
      stem := "DSCF4812", ext := "jpg", source := "fuji"
      b2OriginalKey := "pictures/fuji/2026-11/DSCF4812.JPG"
      sizeBytes := 14280440, widthPx := 6240, heightPx := 4160, capturedAt := 1795799820, monthKey := "2026-11"
      cameraMake := "FUJIFILM", cameraModel := "X100VI"
      focalLength := "23mm", aperture := "f/2", shutter := "1/500s", iso := 320
      gpsLatMicro := some 35003660, gpsLonMicro := some 135778550, locationLabel := "Kyoto, Japan"
      recipeFilm := "Classic Neg."
      recipe := some { film := "Classic Neg.", dynamicRange := "DR400", highlightTone := some (-1),
                       shadowTone := some 2, color := some 2, sharpness := some 0, grainEffect := "Weak / Small" }
      hasRawPair := true, archivedB2 := true, favorite := true, pinnedOffline := true
      tags := ["kyoto", "street", "dusk"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890011"
      stem := "VID_20261124_Gion_Rain", ext := "mp4", mediaKind := "video", durationMs := 24_000, source := "phone"
      b2OriginalKey := "photos/originals/2026/2026-11/20261124_201500_a1f49c11.mp4"
      sizeBytes := 48_620_400, widthPx := 1920, heightPx := 1080, capturedAt := 1795551300, monthKey := "2026-11"
      cameraMake := "Motorola", cameraModel := "Razr 60 Ultra"
      gpsLatMicro := some 35003660, gpsLonMicro := some 135778550, locationLabel := "Kyoto, Japan"
      archivedB2 := true, favorite := true, pinnedOffline := true
      tags := ["kyoto", "street", "dusk"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890002"
      stem := "DSCF4819", ext := "jpg", source := "fuji"
      b2OriginalKey := "pictures/fuji/2026-11/DSCF4819.JPG"
      sizeBytes := 12910120, widthPx := 4160, heightPx := 6240, capturedAt := 1795615920, monthKey := "2026-11"
      cameraMake := "FUJIFILM", cameraModel := "X100VI"
      focalLength := "23mm", aperture := "f/2.8", shutter := "1/250s", iso := 400
      gpsLatMicro := some 35016900, gpsLonMicro := some 135671300, locationLabel := "Kyoto, Japan"
      recipeFilm := "Classic Chrome"
      recipe := some { film := "Classic Chrome", dynamicRange := "DR200", highlightTone := some (-2),
                       shadowTone := some 1, color := some 1, sharpness := some (-1), grainEffect := "Strong / Small" }
      hasRawPair := true, archivedB2 := true, favorite := true, pinnedOffline := true
      tags := ["kyoto", "architecture"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890003"
      stem := "PXL_20261118_1742", ext := "jpg", source := "phone"
      b2OriginalKey := "photos/originals/2026/2026-11/20261118_174209_a1f49c03.jpg"
      sizeBytes := 5420310, widthPx := 4080, heightPx := 3072, capturedAt := 1795023729, monthKey := "2026-11"
      cameraMake := "Motorola", cameraModel := "Razr 60 Ultra"
      focalLength := "24mm", aperture := "f/1.7", shutter := "1/120s", iso := 200
      gpsLatMicro := some 48858400, gpsLonMicro := some 2348800, locationLabel := "Paris, France"
      archivedB2 := true, favorite := false, pinnedOffline := false
      tags := ["street", "coffee"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890004"
      stem := "DSCF4833", ext := "jpg", source := "fuji"
      b2OriginalKey := "pictures/fuji/2026-11/DSCF4833.JPG"
      sizeBytes := 15110920, widthPx := 6240, heightPx := 3510, capturedAt := 1794673800, monthKey := "2026-11"
      cameraMake := "FUJIFILM", cameraModel := "X100VI"
      focalLength := "23mm", aperture := "f/6.4", shutter := "1/2900s", iso := 500
      gpsLatMicro := some 38713900, gpsLonMicro := some (-9139400), locationLabel := "Lisbon, Portugal"
      recipeFilm := "Reala Ace"
      recipe := some { film := "Reala Ace", dynamicRange := "DR400", highlightTone := some 0,
                       shadowTone := some 1, color := some 2, sharpness := some 1, grainEffect := "Off" }
      hasRawPair := true, archivedB2 := true, favorite := false, pinnedOffline := false
      tags := ["coast", "landscape"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890005"
      stem := "IMG_7824", ext := "heic", source := "phone"
      b2OriginalKey := "photos/originals/2026/2026-11/20261109_091422_a1f49c05.heic"
      sizeBytes := 4180200, widthPx := 4032, heightPx := 3024, capturedAt := 1794215662, monthKey := "2026-11"
      cameraMake := "Apple", cameraModel := "iPhone 16 Pro"
      focalLength := "24mm", aperture := "f/1.8", shutter := "1/640s", iso := 80
      gpsLatMicro := some 40634000, gpsLonMicro := some 14602700, locationLabel := "Amalfi Coast, Italy"
      archivedB2 := true, favorite := true, pinnedOffline := true
      tags := ["coast", "portraits"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890012"
      stem := "DSCF4708_Kamogawa", ext := "mov", mediaKind := "video", durationMs := 48_000, source := "fuji"
      b2OriginalKey := "pictures/fuji/2026-10/DSCF4708_Kamogawa.MOV"
      sizeBytes := 96_410_220, widthPx := 3840, heightPx := 2160, capturedAt := 1793041200, monthKey := "2026-10"
      cameraMake := "FUJIFILM", cameraModel := "X100VI"
      gpsLatMicro := some 35011600, gpsLonMicro := some 135768100, locationLabel := "Kyoto, Japan"
      recipeFilm := "Eterna"
      archivedB2 := true, favorite := false, pinnedOffline := false
      tags := ["kyoto", "coast"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890006"
      stem := "DSCF4690", ext := "jpg", source := "fuji"
      b2OriginalKey := "pictures/fuji/2026-10/DSCF4690.JPG"
      sizeBytes := 13480100, widthPx := 6240, heightPx := 4160, capturedAt := 1792954800, monthKey := "2026-10"
      cameraMake := "FUJIFILM", cameraModel := "X100VI"
      focalLength := "23mm", aperture := "f/2", shutter := "1/60s", iso := 1600
      gpsLatMicro := some 35659500, gpsLonMicro := some 139700400, locationLabel := "Tokyo, Japan"
      recipeFilm := "Acros + Ye"
      recipe := some { film := "Acros + Ye", dynamicRange := "DR200", highlightTone := some 1,
                       shadowTone := some 3, color := some 0, sharpness := some 1, grainEffect := "Strong / Large" }
      hasRawPair := true, archivedB2 := true, favorite := true, pinnedOffline := true
      tags := ["street", "monochrome"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890007"
      stem := "CR3_0914", ext := "jpg", source := "canon"
      b2OriginalKey := "pictures/canon/2026-10/CR3_0914.JPG"
      sizeBytes := 18920400, widthPx := 6720, heightPx := 4480, capturedAt := 1792324800, monthKey := "2026-10"
      cameraMake := "Canon", cameraModel := "EOS R5"
      focalLength := "50mm", aperture := "f/1.4", shutter := "1/2000s", iso := 100
      gpsLatMicro := some 47376900, gpsLonMicro := some 8541700, locationLabel := "Zurich, Switzerland"
      hasRawPair := true, archivedB2 := true, favorite := false, pinnedOffline := false
      tags := ["portraits", "architecture"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890008"
      stem := "Screenshot_20261012", ext := "png", source := "screenshot"
      b2OriginalKey := "photos/originals/2026/2026-10/20261012_163011_a1f49c08.png"
      sizeBytes := 1290120, widthPx := 2400, heightPx := 1500, capturedAt := 1791822611, monthKey := "2026-10"
      cameraMake := "", cameraModel := ""
      focalLength := "26mm", aperture := "f/1.9", shutter := "1/320s", iso := 125
      gpsLatMicro := some 35011600, gpsLonMicro := some 135768100, locationLabel := "Kyoto, Japan"
      archivedB2 := true, favorite := false, pinnedOffline := false
      tags := ["landscape", "kyoto"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890009"
      stem := "DSCF4512", ext := "jpg", source := "fuji"
      b2OriginalKey := "pictures/fuji/2026-09/DSCF4512.JPG"
      sizeBytes := 14820010, widthPx := 6240, heightPx := 4160, capturedAt := 1789923600, monthKey := "2026-09"
      cameraMake := "FUJIFILM", cameraModel := "X100VI"
      focalLength := "23mm", aperture := "f/2.8", shutter := "1/800s", iso := 200
      gpsLatMicro := some 38707100, gpsLonMicro := some (-9135500), locationLabel := "Lisbon, Portugal"
      recipeFilm := "Nostalgic Neg."
      recipe := some { film := "Nostalgic Neg.", dynamicRange := "DR400", highlightTone := some (-1),
                       shadowTone := some 1, color := some 3, sharpness := some (-1), grainEffect := "Weak / Small" }
      hasRawPair := true, archivedB2 := true, favorite := true, pinnedOffline := true
      tags := ["coast", "dusk"] }
  , { sha256 := "a1f49c01e8b24d77a01234567890abcdef0123456789abcdef01234567890010"
      stem := "DSCF4504", ext := "jpg", source := "fuji"
      b2OriginalKey := "pictures/fuji/2026-09/DSCF4504.JPG"
      sizeBytes := 13120840, widthPx := 4160, heightPx := 6240, capturedAt := 1789401600, monthKey := "2026-09"
      cameraMake := "FUJIFILM", cameraModel := "X100VI"
      focalLength := "23mm", aperture := "f/2", shutter := "1/400s", iso := 500
      gpsLatMicro := some 48856600, gpsLonMicro := some 2352200, locationLabel := "Paris, France"
      recipeFilm := "Classic Chrome"
      recipe := some { film := "Classic Chrome", dynamicRange := "DR200", highlightTone := some (-2),
                       shadowTone := some 1, color := some 1, sharpness := some 0, grainEffect := "Weak / Small" }
      hasRawPair := false, archivedB2 := true, favorite := false, pinnedOffline := false
      tags := ["architecture", "street"] }
  ]

def curatedDemoLibrary : LibraryResponse :=
  { stats :=
      { totalAssets := curatedDemoTiles.length
        videos := (curatedDemoTiles.filter (·.isVideo)).length
        archivedB2 := curatedDemoTiles.length
        favorites := (curatedDemoTiles.filter (·.favorite)).length
        pinnedFavorites := (curatedDemoTiles.filter (·.pinnedOffline)).length
        pinnedBytes := 108_231_270
        totalOps := 46
        lastHlc := "2026-11-29T07:45:00Z-0001-folio-desktop" }
    tags :=
      [ { tag := "kyoto", count := 5 }
      , { tag := "street", count := 5 }
      , { tag := "coast", count := 4 }
      , { tag := "architecture", count := 3 }
      , { tag := "dusk", count := 3 }
      , { tag := "portraits", count := 2 }
      ]
    recipes :=
      [ { film := "Classic Chrome", count := 2 }
      , { film := "Classic Neg.", count := 1 }
      , { film := "Reala Ace", count := 1 }
      , { film := "Acros + Ye", count := 1 }
      , { film := "Nostalgic Neg.", count := 1 }
      , { film := "Eterna", count := 1 }
      ]
    months :=
      [ { monthKey := "2026-11", count := 6 }
      , { monthKey := "2026-10", count := 4 }
      , { monthKey := "2026-09", count := 2 }
      ]
    tiles := curatedDemoTiles }

end FolioDesktop
