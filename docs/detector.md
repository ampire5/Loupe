# Custom detector

SmartZoom can compose detections from a compatible, user-supplied Core ML object detector alongside Vision's faces,
people, objects and saliency. Loupe ships no models, weights or class-specific setup scripts. Choose models suitable
for your own use and prepare their compiled `.mlmodelc` packages with the model author's tools. The output must be
object observations understood by Vision, such as an object detector exported with non-maximum suppression.

## Controls and remembered choices

- **Shift-Z** or the toolbar **SmartZoom** button applies Auto using the selected profile's priority chain. Repeating
  it reapplies Auto; it does not toggle into another behavior.
- **Option-S / G** switches between Manual and the last SmartZoom behavior. Leaving SmartZoom keeps the achieved view.
- **0** selects Manual + Fit and preserves the selected profile and model. Ordinary fixed zoom presets select Manual.
- **M** selects the next profile; **N** selects the next complete group found on the photo.
- A manual wheel/pinch adjustment affects the current photo; it never teaches a new profile size. **Shift-M** explicitly
  saves the current framed size to the selected profile.

The last profile selection is remembered automatically for its folder. A last-used fallback is restored on later
launches when no explicit global/folder choice overrides it. This does not implicitly save composition parameters or
ordinary zoom preferences. Their save commands remain separate. The current Manual, Pan or Auto behavior also survives
relaunch; Manual remembers which SmartZoom behavior its toggle will resume.

## SmartZoom sidebar

Open SmartZoom from the toolbar. Loupe supplies this native sidebar page. Its header keeps
Preview and Stop beside the viewfinder button that toggles detection overlays. The pencil
edits the selected profile and the plus button creates a profile. Use the arrows beside
Subject to step through detected groups without opening a menu. Choose Automatic in the
Subject menu to follow the profile chain again. These controls stay available in all three sections.

- **Camera** controls [Cinematic Motion](cinematic-smart-zoom.md). Preview plays once from the
  current view in SmartZoom or Cinema. Cinema also plays on deliberate photo steps. Stop holds the visible frame.
  Save to profile stores the camera alone for the selected named profile. Revert discards its draft.
- **Framing** controls subject size, margins, zoom, protection, stability and weights.
  Save to profile stores composition and camera together. Save for folder keeps folder overrides.
- **Tools** contains model selection, detection overlays, saved crops, learning and object feedback.

## Model selector

Open **SmartZoom → Tools**. The **Detection** menu lists local compiled models and their
input resolution when metadata provides it. The list includes `~/Library/Application Support/Loupe/Models`, the
configured model's directory and the selected model's directory. **Browse…** opens a file picker for another local compiled model.

Selecting a model loads and validates it off the main thread, preserving the profile and its composition settings.
You can create, select and edit a profile without its model. The sidebar identifies Vision fallback
while the selected model is unavailable. The profile keeps its own chain, weights and saved options.
The last model selection survives relaunch. An unavailable remembered model falls back to the configured model.
An incompatible or failed model leaves the previous selection active and shows an error in the panel.

A model change invalidates pending framing and existing crop overlays, then analyses the current photo again when
SmartZoom is enabled. Boxes from another model cannot be reused as if they were from the selected model. Manual mode
starts no photo analysis. Catalog enumeration and model loading run off-main; the model cache is bounded.

## Profile editor

In the SmartZoom Slot panel, use **New profile…** to create a profile or **Edit profile…** to change the selected one.
For the built-in Vision fallback, use **Edit Vision settings…** and **Apply to tab**; no custom model is required.
Use **Framing → Save for folder** to retain those overrides for the folder. Vision itself remains a built-in profile.

Select categories from your configured model mappings, then **Add** a priority rule. Select multiple model categories
to require them together. Vision categories are individual fallback rules. Select a rule to replace or remove it;
**↑ / ↓** changes its priority. The first complete group found on a photo wins.

Each category has a weight from 0.25 to 4. **Weight per type** shares that weight among instances of the same type;
**Weight per object** gives it to each instance. Adjust target size, maximum auto zoom, margin and Pan overflow in
the same editor. Categories come from your local model configuration; the editor does not invent detector labels.

**Circle radius** controls the circle at each box's centre: 100% is the largest circle inscribed in the box, measured
in oriented image pixels. The selected circles form one enclosing rectangle. Smaller radii give a tighter crop;
larger radii include more context. A category's **Radius** overrides the profile setting; **Default** inherits it.
Existing face-to-head expansion applies before the circle is measured.

**Max cut** limits the crop independently on every edge of every object of that category. `0%` retains its complete
detected box, `5%` permits up to 5% of its width at each horizontal edge and 5% of its height at each vertical edge.
**Off** explicitly disables protection; **Default** protects Vision faces and configured head classes at 0% and
leaves other classes unrestricted. Select a category to edit its **Protection padding**, which grows the protected
box before applying the cut allowance. It cannot restore content absent from the source photo.

**Protect all found** applies these policies even to classes outside the chosen group. **Protect selected group**
only protects that group's classes. Framing first tries a shift at the desired scale, sacrificing ordinary group
margin if necessary; only an impossible fit reduces zoom, by the smallest required amount. Pan with **Keep zoom**
retains scale and reports when full protection is impossible. Manual gestures remain unrestricted.

**Keep similar photos steady** reuses the preceding centre for near-identical targets, while checking the new
photo's protection constraints. The panel explains protection shifts and zoom reductions. **Show detections and
frame** also draws circles and the required protected regions. Global controls apply immediately in the Slot panel;
class changes use the profile editor's Save/Cancel workflow.

**Create profile / Save profile** writes the draft to your private `detector.conf`, selects the profile and preserves
Manual/Pan/Auto. **Cancel** leaves the file unchanged. Loupe keeps a backup before the first editor write and reports
validation or write errors in the sheet. Profile edits affect all windows; model selection remains independent.

## detector.conf

This local file, next to `loupe.conf`, defines class mappings and composition profiles:

```
detector = off
model = ~/Models/pets.mlmodelc
look = whole, people
mode = play
score = 0.5
margin = 8%
max-zoom = 100%
circle-radius = 100%
protection-margin = 0%
protection-scope = all
steady-framing = yes

[classes]
CAT_FACE = cat
DOG = dog
BALL = ball

[play]
chain = dog+ball, ball, cat, face, person, object, saliency
size = 65%
weights = dog:1.25, ball:1
weight-normalization = class
pan-overflow = fit
circle-radii = dog:125%,ball:75%
max-crop = face:0%,cat:5%,dog:off
protection-margins = cat:8%

[pets]
chain = cat+dog, cat, dog, face, person
size = 70%
```

The first complete group in the chain wins. A `+` group requires every named type and includes all instances of those
types; distance does not reject it. Their circles form one rectangular frame. Weights affect the desired centre,
while circle support, per-class protection, photo bounds and scale limits constrain the result. Auto never goes below Fit. Pan only never zooms
in; `pan-overflow=fit` reduces scale when necessary to fit the group, while `keep` preserves scale and keeps an object
visible if the weighted centre lands in empty space.

### Adaptive framing

Set `protection-scope = selected` and `adaptive-context = 25%` in a named profile to opt in.
Keep higher priority combinations ahead of their subsets. For example, put `cat+ball` before
`cat` if the pair should win whenever both detections are present.

Auto first frames the selected group. Use `max-crop` to specify which additional detector categories
are eligible for protection. A zero cut protects the whole box. Configured heads with protection enabled
remain required. For each other eligible category, Loupe measures how much of its most clipped protected
region is missing. It tries a second framing that includes all these regions. At 25%, one completely
missing category can justify keeping 75% of the original scale, two can justify keeping 56.25%.
A partial cut counts proportionally in log scale. If a pan is enough, no zoom is sacrificed.

The default is zero. The option accepts 0–100% and leaves Pan and all-object protection unchanged.
Cinema uses the adaptive view to establish the scene, then allows separate views of the subjects.

### Configuration compatibility

Legacy `reach` and `min-frame` are accepted for configuration compatibility but do not reject complete groups or
control the new composition. Changing a profile does not need inference again; changing a model or class mapping does.

Radius factors accept 25–200%, protection padding 0–50%, and maximum cut 0–49% per edge or `off`. Per-class maps replace
their inherited map when specified; an empty map removes overrides and restores built-in class defaults. The same
options are retained by tab/folder SmartZoom overrides and **Save to profile**.
