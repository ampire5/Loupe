# Photo collage layout research

For a selection of photos on a fixed canvas, start with non-overlapping rectangles and evaluate the
crop each rectangle requires before choosing a layout. Treat overlapping prints and blended montages
as separate styles. Each changes what the viewer can see. These are design proposals for Loupe.

## Rectangles and gutters

Atkins's [Blocked Recursive Image Composition](https://doi.org/10.1145/1459359.1459496)
(ACM Multimedia 2008) represents a layout as a binary tree. Each cut splits a block horizontally
or vertically. The solver preserves photo proportions and gutter widths while trying to match
requested relative areas and fill the page. The authors' [worked example, §4 and Fig. 4.1](https://shiftleft.com/mirrors/www.hpl.hp.com/techreports/2008/HPL-2008-199.pdf)
leaves space along one axis. Recursive cuts also exclude arrangements with no straight cut across
the entire block.

For example, two square photos side by side on a square canvas without gutters can fill only half
the page at full framing. Filling both columns instead removes half of each photo. If cropping is
forbidden, allow margins. If full coverage is required, compare alternative splits and photo assignments
using the actual content lost. Never stretch the photos.

## Crops within a cell

[Zeng et al. (CVPR 2019)](https://openaccess.thecvf.com/content_CVPR_2019/papers/Zeng_Reliable_and_Efficient_Image_Cropping_A_Grid_Anchor_Based_Approach_CVPR_2019_paper.pdf)
rank a bounded set of crops using grid anchors. Their Fig. 1 shows how a poor composition can overlap
a reference more closely than another good composition. [SAC-Net](https://link.springer.com/article/10.1007/s41095-021-0263-3)
conditions crop recommendations on a supplied subject window. Identifying the intended subject remains
a separate decision.

For each cell, try a centered crop and offsets around salient regions at the exact cell ratio.
Preserve user-marked subjects as constraints. Use automatic saliency as a preference, since a bright
background may draw attention away from the intended subject. If no crop can include two marked
subjects, try a wider cell or fit the whole photo. Keep manual reframing available.

## Overlapping photos and blended seams

- [Wang et al., Picture Collage (CVPR 2006), Fig. 3](https://www.microsoft.com/en-us/research/wp-content/uploads/2016/02/picturecollage_cvpr06.pdf)
  show how maximizing total visible salience can leave one photo nearly hidden. They balance the
  visible fraction of salient content across photos while reducing empty space. For overlapping
  prints, check each photo after canvas clipping and the combined occlusion of every layer above it.
  Their largest-region approximation can miss a second subject.
- [Rother et al., AutoCollage (SIGGRAPH 2006)](https://www.microsoft.com/en-us/research/wp-content/uploads/2006/08/autocollage_rotheretal_siggraph2006.pdf)
  select representative images, use graph cuts to choose seams, and blend masks around joins.
  They report cuts through missed faces and abrupt transitions at texture edges. Keep every explicitly
  selected image and fall back to a visible border when a seam would cross a protected subject.

## Judging the result

[Bianco and Ciocca, Table 5](https://arxiv.org/pdf/1506.00527) learned preferences from human
rankings using criteria including face visibility and the shape of the remaining visible regions.
Their rankings cover five themed datasets. They do not establish universal weights for Loupe.

Compare candidate layouts side by side with the same photos, canvas and gutters. Include panoramas
mixed with portraits, groups near opposite edges, low-contrast subjects and repeated textures.
Record missing photos, cut subjects and the worst visible fraction per photo separately from viewer
preference and manual corrections. A high average can hide the one failure that spoils a collage.

## Proposed feasibility test for Loupe

Let R be the canvas width divided by height after removing intentional gutters. A source
has aspect a and its protected bounding box including padding spans fractions u and v
of its width and height. For an axis-aligned cell with aspect r, a full-bleed crop exists
exactly when a·u ≤ r ≤ a/v, assuming unrestricted resolution, translation and zoom.
Indeed, a maximal inscribed crop spans min(1,r/a) by min(1,a/r) in source coordinates.
Both dimensions must contain the box. Each origin can then slide in the intersection of
[0,1−span] and [boxMax−span,boxMin]. Rank positions inside these intervals by headroom,
gaze direction and distracting tangencies. Reject candidates exceeding the zoom or pixel budget.

For two columns, intersect [a₁u₁/R, a₁/(Rv₁)] with
[1−a₂/(Rv₂), 1−a₂u₂/R] and the allowed lead share. For rows, swap axes and invert aspects.
This also gives a fast bound for larger slicing trees. Combine child aspect intervals
by addition for columns and reciprocal addition for rows with zero gutters. With fixed
pixel gutters, propagate feasible widths at given heights or evaluate discrete pixel splits.
Keep several alternatives per subtree so that the final comparison can include visual balance.

If an interval is empty, the upper bound on the cell's photographic coverage is
min(1, r/(a·u), a/(r·v)). For two uncropped 3:2 photos in 16:9, equal columns leave
40.7% blank. A 2:1 split leaves 34.2% blank overall and 60.5% in the smaller cell.
Trial rejection thresholds for ordinary rectangular pairs are 10% blank overall or 20%
in any cell. Calibrate on held-out sequences. Exclude decorative reflection, count real
background as image content and measure union coverage after clipping and alpha composition.
Track subject visibility and minimum readable area separately for overlays.

Try a different partition, a related detail or staggered presentation if both wide views
cannot fit. For a shaped seam, search a low-cost path outside both projected protected
masks, penalizing sharp turns and strong texture differences. For a cutout, check the
matte for fragmentation, holes, clipped edges and halos at display scale. Compare local
lightness, color temperature and focus at the proposed join. Keep an explicit border or
a separate view if a clean join is unavailable.

## Sequence acceptance

Evaluate the final projected views including fallback paths. An inset below the minimum
magnification can disappear during rendering, turning overview / detail / overview into
three similar stops. Resolve this before playback and compare the resulting adjacent views
by source, visible crop, projected scale and emphasis. Retain the same crop in a later
sequence when its role changes. Freeze accepted stops for reverse navigation. Record the
planned and actual source IDs, crop rectangles, inset gain, rejection reason and event-map
availability in a local diagnostic replay. Test both initial loading and a warmed index.
