# SmartZoom profile and route checks

On an Apple M4 Max, the debug app ran five rounds of `--smartzoom-bench` with nine
local director profiles. The first window used a 340 pt slot and subsequent windows
used 440 pt. Measurements are main-thread CPU milliseconds including layout and
transaction flush. No physical Intel Mac was available.

| Action | Maximum ms |
|---|---:|
| Show in first window | 100.852 |
| Show in subsequent new windows | 69.778 |
| Return to existing panel | 7.156 |
| Switch profile in the panel fixture | 5.047 |
| Change subject | 2.382 |
| Change workflow | 6.982 |
| Camera page, including returns | 11.705 |
| First visit to Framing | 37.027 |
| First visit to Tools | 27.502 |

The fixture measures control updates with a synthetic selection. It excludes image
decoding, detector inference and file writes. Use a disposable `LOUPE_CONFIG_DIR`
with a copy of your own detector settings to exercise the director-specific controls.

The optional `localDirectorReplay` test reads `detector.conf` and `photos.json`
from `LOUPE_DIRECTOR_REPLAY`. Supply a JSON array of records containing a CGSize
under `size` and a Codable SubjectBoxes under `boxes`. Keep these inputs outside
the repository. A local run of 87 records across nine profiles exercised 783 cases
in 2.45 s in a debug build. The comparison holds the candidate views fixed when
testing route changes and checks preservation of the last stop. The run measures
changes in behavior, not viewer preference.

The camera retains at most four stops. Keeping the endpoint fixed bounds the search
to 16 ordered subsets and at most 16 distinct directed transitions from the start or
between views. Both the route and framing scorers fall back on the original policy
for more than 64 relevant objects. This is a safety cutoff rather than an optimal
performance threshold.
