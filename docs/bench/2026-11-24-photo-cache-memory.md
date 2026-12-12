# Photo cache memory on Apple silicon

Measured on a MacBook Pro with M4 Max, 36 GiB and macOS 27.2.1. For the photo pyramid's private 528 × 528 BGRA
texture array, `MTLTexture.allocatedSize` and `heapTextureSizeAndAlign` both reported 1,327,104 bytes per slice
at array lengths 1, 4, 16 and 64. The geometry estimate was 1,115,136 bytes per slice. Metal allocated 19.0% more. The pre-upload estimate now uses the device's
size query. Resident bytes come from the textures themselves and exclude their sampling views.

A live release process had 9.36 GiB of physical footprint and an 11.04 GiB peak. The OS attributed 6.87 GiB to
owned unmapped graphics memory and 1.06 GiB to IOSurface. Sizes matching integer multiples of the measured
texture slice accounted for 6.13 GiB of the owned unmapped graphics allocation. The snapshot cannot identify
which cache entries or viewers owned those regions.

## Navigation replay

`LoupeBench replay --screen 6144x3456 --limit 32 --script backfast|pingpong --conf <config> <folder>` on two real
photo folders. Debug builds from the same source revision with and without Metal accounting. The two configs
copied the same photo-cache and JXL settings, differing only in `cache-memory`. Each row is a single timed run.
Peak process footprint and peak Metal allocation measure different views of the same process memory.

| Workload | Limit | Accounting | Peak footprint (MiB) | Peak Metal (MiB) | Sharp before next step | Sharp on arrival |
|---|---:|---|---:|---:|---:|---:|
| JPEG XL, 15 forward and 14 back at 100% | 4 GiB | Nominal | 7077 | 5189 | 5/29 | 5/29 |
| JPEG XL, same sequence | 4 GiB | Metal | 6359 | 4358 | 4/29 | 3/29 |
| JPEG XL, same sequence | 2 GiB | Metal | 4060 | 2397 | 1/29 | 0/29 |
| JPEG, 20 alternating steps at 100% | 4 GiB | Metal | 3770 | 3580 | 20/20 | 20/20 |
| JPEG, same sequence | 2 GiB | Metal | 2616 | 2267 | 20/20 | 20/20 |

Both JPEG runs had a 1 ms median to sharp. The JPEG XL timing percentile uses only steps that showed a sharp
image, so the success and hit counts are the comparisons here. The 2 GiB JPEG XL run reduced peak footprint
by 2299 MiB, with fewer steps served from cache. The JPEG run reduced peak footprint by 1154 MiB with the
same hit count for this two-photo pattern. The replay exercises navigation and uploads with a simulated viewer.

## Return to a tab

A separate debug probe replayed the cache lifecycle of four tabs in the JPEG XL folder at 100% zoom. It warmed
the tabs at offsets 0, 8, 16 and 24, then made eight returns in reverse and forward order. It measured from a
cache activation to the presence of level 0 at a 5 ms polling interval. The runs shared a process and used
the order 4, 2, 2, 4 GiB. This measures cache availability and reload time through the real decoder and
Metal uploader. AppKit tab choreography and presentation time are outside the probe.

| Limit | Sharp on activation, runs 1 and 2 | Median to sharp (ms), runs 1 and 2 | Sampled peak footprint (MiB), runs 1 and 2 |
|---|---|---|---|
| 4 GiB | 8/8, 8/8 | 7.0, 6.6 | 5420, 5582 |
| 2 GiB | 2/8, 2/8 | 1711.0, 1973.5 | 3604, 3427 |

The probe held a reference to each tab's last pyramid, then hid the tabs and forced the cache budget to zero.
All four runs released every borrowed texture. After unregistering the sessions and settling for three seconds,
the cache held zero bytes and process footprint was 816–838 MiB. The footprint also covers other allocations
in the Swift test host. The regression test detects the old behavior by keeping a reference to an evicted
pyramid and checking whether any of its levels are still resident.

On these workloads, 2 GiB was sufficient for the JPEG pair. The large JPEG XL workflow benefited from 4 GiB,
especially on tab returns.

## Cost-sensitive tab retention at 2 GiB

The historical tab probe is now available as `LoupeBench replay --script tabreturn --limit 32 --screen 6144x3456 --conf <config> <folder>`.
It warms indices 0, 8, 16 and 24 at 100%, waits for level 0 and dwells for another 400 ms. It revisits
24, 16, 8, 0, 0, 8, 16 and 24. Two of the eight activations select the already-active tab in each run.
A hit counts level 0 on activation. Time to sharp includes the activation and the first level-0 observation
at a 5 ms polling interval. Footprint is sampled at the end of each dwell. Outstanding decodes drain after
the measured sequence. The final cache byte count includes both tiers when the GPU has a separate budget.

The follow-up used the first 32 files in playlist order from a mounted folder of real 130 MP JPEG XL photos.
Both builds used a 2 GiB unified cache, 50% inactive keep share, one full neighbour, 20 previews, 24 files
and 10/2 current/background JXL threads. A one-second CPU sample showed libjxl's full decode inside
neighbour preview generation, including inverse DCT and edge-preserving filtering.

The candidate ranks inactive full photos by the time spent waiting for their last full decode, divided by
the estimated Metal bytes above preview. A resident level 0 earns the score. A full image that has already
been evicted scores zero. The active tab and visible pins keep their existing protections. In the final
candidate, cheaper hidden previews displaced by a full photo can return if they fit the remaining share.

The single-tab `backfast` replay completed zero of 15 forward steps at level 0 before the next 1.5-second
step in either build. On the 14 faster reverse steps, both completed two sharp. Two control steps and one
candidate step were sharp on arrival. A separate workload tests forward browsing with all three hidden
tabs retaining their shares. With 32 files, `tabreturn` continues in the fourth tab from index 24 through 31
at 2.5 seconds per step, using the navigation replay's dwell, visibility and pinning rules.

| Four JXL tabs | Sharp on activation | Median to sharp (ms) | Mean of misses (ms) | Maximum (ms) | Sampled peak footprint (MiB) |
|---|---:|---:|---:|---:|---:|
| Control, first pair | 2/8 | 1670.8 | — | 1813.6 | 2874 |
| Candidate, first pair | 4/8 | 847.3 | — | 2204.5 | 2979 |
| Final candidate, reverse-order pair | 4/8 | 728.0 | 1602.6 | 1879.7 | 2930 |
| Control, reverse-order pair | 2/8 | 1838.6 | 1936.0 | 2140.0 | 2931 |

Both controls hit only the two repeated activations. Each candidate also hit on two of the six changes of
tab. With four hits, the median averages one hit and one miss. The first candidate had a slower worst
return. The reverse-order pair includes per-miss timing, preview restoration and the four-tab forward
workload. Both builds reached level 0 on all seven forward steps by the next step. None were sharp on
arrival. The control took 1958.9 ms mean and 2329.9 ms maximum to sharp. The candidate took 1742.4 ms
mean and 1929.2 ms maximum. Each process held zero cache bytes after unregistering all four sessions.
These timings measure cache availability on the M4 Max. AppKit presentation adds its own work.

A JPEG sanity run used the first 25 local JPEGs from the existing 720p–4K benchmark fixture with the
same screen, settings and activation sequence. Both builds hit 8/8. Median return was 2.2 ms for the
control and 2.3 ms for the candidate, maximum 2.4 ms for both. Both sampled 924 MiB peak footprint and
released all cache bytes after unregister.

### Large local JXL files

On M4 Max, release LoupeBench ran `--methods read,jxl-dc,jxl-full <folder>` on two local
sets. Each method warms once per folder. The DC method uses Loupe's decoder and includes
the header and BGRA conversion. The full method measures libjxl RGBA output. Both run on
bytes already in memory and exclude upload and presentation.

| Files | Read median | DC median / p90 | Full median / p90 |
|---|---:|---:|---:|
| 35 JPEG transcodes, 8.3–151.3 MP | 1.4 ms | 13.9 / 14.6 ms | 95.9 / 99.3 ms |
| 7 RGB+alpha, 33.2 MP | 4.9 ms | unavailable on all seven | 543.5 / 587.4 ms |

The viewer can satisfy a fine preview request by returning level zero directly. This also
happens for a current JXL without a DC preview. The cache previously ranked these entries
as having no measured reload cost until a separate full request decoded them. It now records
the time to obtain level zero from either request. The timings shown in the status bar still
describe the request that ran. Trimming the resident full level removes its retention score.

A local four-tab replay used the first 25 transcodes at 6144×3456, with the 2 GiB settings
above. Before and after, 4/8 activations were sharp on arrival (2/6 actual tab changes), peak
sampled footprint was 2174 MiB, and unregistering all tabs released every cache byte.
One run per build gave 123.2 / 113.3 ms median to sharp and 270.9 / 248.2 ms maximum.
This pair establishes matching hits and footprint. It does not establish a latency speedup.

## December 12 rapid navigation

The replay now reports usable pixels and time with sufficient decoded detail at the selected scale. It samples
cache updates, independently of display presentation. A rapid step is shorter than the existing dwell threshold.
The longer stop has its own time-to-detail measurement. Departure tails cover completed decode or upload stages
that began while their photo was selected, up to its next visit. The no-revisit subset could only be useful beyond
the measured replay. These are elapsed stage times and can overlap. A JXL decoder may decode level zero then
return a smaller preview. The level-zero overlap counter only covers the reported output level.

On the M4 Max, the same debug replay and 2 GiB cache were used for each pair. The JXL fixture was a local
7680 × 4320 lossless transcode linked under separate names. The local JPEG fixture contained 720p through 4K
files. After two consecutive fast moves in one direction, the candidate deferred previews beyond the next and
previous photos. The dwell or a zoom needing full detail restored the ordinary plan. Full requests and compressed
file retention followed the same rules in both runs. Rapid steps in this script are 60 ms apart.

| Workload | Rapid dwell with sufficient detail, control → candidate | First usable at stop, ms | Sufficient detail at stop, ms |
| --- | ---: | ---: | ---: |
| JXL 6144 × 3132, pair 1 | 2% → 0% | 43 → 46 | 597 → 560 |
| JXL 6144 × 3132, pair 2 | 0% → 0% | 41 → 21 | 563 → 491 |
| JXL 3840 × 2160 | 0% → 0% | 99 → 34 | 887 → 1086 |
| JPEG 3840 × 2160 | 37% → 88% | 110 → 15 | 110 → 15 |

The JXL controls recorded no distant full-goal decode overlap during rapid steps. Distant preview or coarse
requests that returned level zero overlapped them by 2350–5053 ms across these runs. This describes concurrent
work, rather than a measured delay to a particular preview. The candidate improved the single JPEG run but
did not improve rapid detail on JXL, and its 4K JXL stop took longer to reach sufficient detail. The app retains the
existing cache plan. A control on the local JXL fixture also exercised reversal, distant jumps and tab return.
The tab replay returned sharp in 8/8 activations with a 7.5 ms median and 14.9 ms maximum at a 1611 MiB peak.
These are local cache-availability measurements. SMB and physical screen presentation remain unmeasured here.

### Follow-up on the near-preview policy

On the same M4 Max, each four-run group used control, candidate, candidate, control. The local fixture repeated
one 7680 × 4320 lossless JPEG transcode under 64 distinct paths. Cache and navigation settings stayed at 2 GiB,
`show-blurry=always` and 49 rapid steps at 60 ms before the long stop. The optimized benchmark was built from
`7216d43` with the experimental planner switch and a stage trace on the burst stop. The installed app was outside
the experiment.

| Build and Fit size | Rapid steps reaching usable pixels, control / candidate | Rapid time with sufficient detail, control / candidate | Sufficient detail at the stop, control / candidate |
| --- | ---: | ---: | ---: |
| Debug, 3840 × 2160 | 20–46 / 47–48 of 49 | 0–2% / 0–2% | 772–829 / 523–648 ms |
| Debug, 960 × 540 | 49 / 49 of 49 | 78–80% / 80–82% | 20–23 / 19–21 ms |
| Release, 3840 × 2160 | 46 / 46 of 49 | 4% / 4% | 72–79 / 78–80 ms |

The same file supports a 960 × 540 DC image at pyramid level 3. That meets the smaller Fit target. A 4K Fit
requests level 1, so `JXLDecoder.preview` has to decode the entire source. The viewer path on memory-resident
input took a median 42.3 ms for the current photo and 198.6 ms for a neighbour. The latter uses fewer workers
and resamples to level 1. The DC path took 3.8 ms and the isolated file read took 0.6 ms. These are medians of
12 repetitions of the same source. They exclude upload and presentation.

After the three frames warmed during the opening dwell, steps 4–49 had at most 0.6 ms of total sufficient detail
per release run. The opening frames account for almost all of the measured 4%.

At all four release stops the target bytes arrived about 1 ms after selection. The preview decode started without
a measurable wait after its request, took 42–44 ms, and returned level 0. Uploading the result took another
21–25 ms, including construction of the lower levels. These two stages already take 63–69 ms in sequence.
Sufficient detail took 72–80 ms total. The first coarse image was ready in 8–14 ms. Uploading that coarse image
precedes the full preview decode on the current-photo path. Faster arrival of coarse pixels and meeting a 60 ms
deadline at level 1 are separate outcomes.

The original 199 ms stop regression did not reproduce. Sampling the debug replay found a hot Swift
RGBA-to-BGRA loop. The standalone libjxl RGBA method uses its own worker pool and skips that conversion. It took
33.5 ms in debug and 33.0 ms in release, so its numbers do not account for the longer debug viewer path.
The earlier overlap counter assigns distance when the work overlaps a visit. A decode started while its photo
was current can appear as distant on a later step. The counter also misses full-source decodes that return a
downsampled level. The release stop traces directly measure the target photo's wait and decode stages.

A separate release probe enabled the existing local lookahead path for just the next JXL, keeping the ordinary
preview plan. In two candidate runs around a control, the stop improved from 81 ms to 69–72 ms. The stop's
bytes were available 58–64 ms before selection, but both preview decodes were still queued when the photo
became current. The queued job was cancelled and started again at current priority. During the rapid steps,
sufficient detail was present for 4.5% of dwell in the control and 4.5–5.6% with lookahead. Usable pixels fell
from 46 to 40–41 of 49 steps. This one-photo lead did not produce sustained sharp navigation on the 8K fixture.

A second release series used 64 different JPEG originals transcoded losslessly to JXL, with dimensions
from 1280 × 720 to 3840 × 2160. It replayed the same 4K Fit sequence in control, candidate, candidate, control
order. The regular plan had sufficient detail for 74–77% of rapid dwell and 22 of 49 steps arrived already
sharp in each run. Restricting the plan to near previews gave 65–66% of rapid dwell and 15–16 arrivals already
sharp. All four stops reached sufficient detail in about 10 ms. The candidate reduced useful lookahead on this
mix, where many previews could finish before their photos were selected. Both fixture series used local data and
measured cache availability ahead of display presentation.
