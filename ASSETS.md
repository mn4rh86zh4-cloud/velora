# VELORA • Asset Inventory, Provenance, Contrast Audit & Art Status

All assets bundled in **VELORA • Football in Motion** are **100% original, first-party authored or procedurally synthesized locally within this repository**. Zero extracted game assets, zero real-world player names or likenesses, zero third-party copyrighted sound samples, and zero altered real-world club badges are used.

---

## 1. Asset Provenance & License Registry

| Asset Path / Generator | Category | Author | Source / Pipeline | License | Status |
|---|---|---|---|---|---|
| `Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` | Brand Icon (`1024×1024`) | Velora Technical Art | Original Split-V Warm Ivory (`#F4EFE6`) & Burnished Copper (`#C87544`) monogram on Deep Midnight Blue (`#0A1122`) | First-Party Original (MIT / Project License) | **Completed** |
| `Resources/Assets.xcassets/badge_*.imageset/*.png` & `VeloraBadgeRenderer` | 16 Club Emblems (8 as PNG assets, all 16 drawn in code) | Velora Technical Art | Original geometric vector crest silhouettes rendered via CoreGraphics & offline PNG rasterizer | First-Party Original (MIT / Project License) | **Completed** |
| `Resources/Data/clubs_and_rosters.json` | 16 Clubs & 288 Fictional Athletes | Velora Game Design | Original club identities, tactical profiles, non-clashing kits, and 288 fictional athletes (`18` per club; the 144 for clubs 9–16 generated with a fixed seed and checked against a blocklist of real players' surnames) | First-Party Original (MIT / Project License) | **Completed** |
| `Resources/Data/skill_moves.json` | 8 Skill Move Definitions | Velora Gameplay Engineering | Editable biomechanical timing, entry speeds, preferred-foot mirroring, contact timestamps & tackle windows | First-Party Original (MIT / Project License) | **Completed** |
| `Resources/Data/localization.json` | Trilingual UI Strings (`en`, `fr`, `ar`) | Velora UX Team | Original English, French, and RTL Arabic football editorial localization | First-Party Original (MIT / Project License) | **Completed** |
| `Shaders/VeloraShaders.metal` | Metal 3 GPU Shaders | Velora Graphics Engineering | 4-bone GPU vertex skinning, cloth micro-normal & skin lighting, SDF pitch turf + contact shadows, instanced crowd, deformed goal net, sharpening upscaler | First-Party Original (MIT / Project License) | **Completed** |
| `Sources/VeloraApp/VeloraMeshAndBadges.swift` (`VeloraStadiumMeshBuilder`) | 3D Stadium, Floodlights, Goal Nets & Ball | Velora Technical Art | Procedural 4-stand stadium bowl, cantilever copper-trimmed roofs, corner floodlight towers, `16×10` deformable goal net, 32-panel match ball | First-Party Original (MIT / Project License) | **Completed** |
| `Sources/VeloraApp/VeloraMeshAndBadges.swift` (`VeloraAthleteMeshBuilder`) | 3-Tier LOD 19-Bone Skinned 3D Athletes | Velora Technical Art | Anatomically proportioned 19-bone procedural lofted athlete stand-in rigs (varied height, build, 6 skin tones, hair crown, facial eye/nose planes, kit patterns, boots) | First-Party Original (MIT / Project License) | **Development Procedural Stand-In (Flagged Below)** |
| `Sources/VeloraApp/VeloraAudioAndHaptics.swift` (`VeloraAcousticDirector`) | Spatial Stadium Audio & Haptics | Velora Audio Engineering | Offline synthesized 44.1 kHz PCM buffers (leather boot strikes, metallic post ring, net cord snap, dual-tone pea whistle, crowd swell/roar, club chants) + `CoreHaptics` | First-Party Original (MIT / Project License) | **Completed (Studio Foley Upgradeable)** |

---

## 2. Explicit Missing Final Art Flag (Procedural Character Stand-Ins)

> **IMPORTANT ART STATUS DISCLOSURE**
> Per the Velora build contract (*"Procedural stand-ins are for development only. Clearly flag missing final art"*):
> - **3D Athlete Character Meshes & Facial/Hair Sculpting (`VeloraAthleteMeshBuilder`)**: Currently implemented as **3-tier LOD, 19-bone GPU-skinned anatomically proportioned procedural lofted stand-in meshes** with procedural cloth weave micro-normals, nose-bridge/eye facial planes, and kit pattern shaders so the entire game builds and runs self-contained offline with zero external asset dependencies. **Final hand-sculpted ZBrush/Blender artist character topology, baked normal/ORM texture maps, and sculpted hairstyle variations remain to be authored before commercial App Store ship.**
> - **Stadium Crowd Chants & Commentary Foley (`VeloraAcousticDirector`)**: Currently powered by deterministic offline PCM acoustic synthesis so every boot touch, post hit, net ripple, whistle, and club chant functions reliably offline without third-party sample licensing risks. **Multi-microphone live stadium crowd recordings and recorded leather/turf Foley stems are recommended for final commercial master polish.**

---

## 3. Sixteen Original Fictional Clubs & Kit Contrast Verification

Every club pairing (`16 × 15 = 240` combinations) is verified automatically by `KitContrastChecker.resolveMatchKits` (`VeloraModels.swift` & `VeloraPhysicsAndRulesTests.swift`) across both standard and **High Contrast** accessibility modes, guaranteeing clash-free Home, Away, and Goalkeeper kits.

| Code | Club Name | Crest Silhouette | Home Kit | Away Kit | GK Kit | Base Formation |
|---|---|---|---|---|---|---|
| `PAZ` | **Port Azur FC** | Copper lighthouse on navy circle | `#0E1D38` Navy / `#C87544` Copper pinstripes | `#F4EFE6` Ivory / `#1A355E` Slate diagonal sash | `#2ED6A1` Seafoam | `4-3-3` |
| `SRV` | **Sirocco Vale** | Ivory dune on rust lozenge | `#9E3E24` Terracotta Rust / `#F4EFE6` Ivory band | `#161821` Obsidian / `#E3A857` Sand Gold | `#33C4D8` Turquoise | `4-2-3-1` |
| `ATB` | **Atlas Bloom** | Violet cedar in open arch | `#4B256D` Royal Violet / `#C88E4B` Cedar halves | `#EFEBF7` Alabaster / `#4B256D` Violet pinstripes | `#F2B830` Amber | `4-3-3` |
| `NMA` | **Northmere Athletic** | Teal heron over two waves | `#136F78` Estuary Teal / `#F0F6F7` White stripes | `#242B33` Charcoal / `#D98A3C` Amber | `#E84C5C` Crimson | `4-4-2` |
| `CDF` | **Caldera Forge** | Gold anvil spark in hexagonal basalt shield | `#7A1824` Volcanic Crimson / `#E6A93B` Gold stripes | `#DCE1E8` Ash Silver / `#7A1824` Crimson band | `#A6E22E` Lime | `3-4-3` |
| `VDC` | **Veridian Crown** | Emerald three-leaf spire on diamond escutcheon | `#165C3E` Forest Emerald / `#C8A252` Gold solid | `#F3EDE0` Champagne / `#165C3E` Pine sash | `#8F5CF6` Violet | `4-2-3-1` |
| `SLR` | **Solstice Reyes** | Ochre sunburst wheel framing twin pillars | `#D4882A` Saffron Ochre / `#14264C` Cobalt halves | `#14264C` Cobalt / `#FAF3E3` Cream pinstripes | `#FF6B57` Coral | `4-3-3` |
| `BMH` | **Brumeux Harbor** | Silver anchor-compass rose in octagonal crest | `#2C3B4D` Steel Slate / `#7CD4E8` Ice Cyan band | `#F0F4F7` Fog White / `#6E1D35` Claret | `#F5C531` Signal Gold | `5-3-2` |
| `KSH` | **Kestrel Heights** | Heron double wave crest, `#2F7FC1` / `#F4EFE6` | `#3D8FD1` Plateau Sky (chest band) | `#2A2F3A` Slate Gust (solid) | `#F2A93B` Amber Kite | `4-4-2` |
| `EMC` | **Ember Coast United** | Anvil hex shield crest, `#14161C` / `#E0561F` | `#E0561F` Molten Stripe (vertical stripes) | `#E8DCC4` Ash Sand (solid) | `#3FD0E8` Cinder Cyan | `4-3-3` |
| `LMP` | **Lumen Park** | Sunburst pillars crest, `#1E2A24` / `#8BC34A` | `#8BC34A` Greenhouse Lime (chest band) | `#EEF3EA` Frosted Pane (pinstripes) | `#9B4BD8` Violet Prism | `4-2-3-1` |
| `ORV` | **Orchard Vale Athletic** | Cedar open arch crest, `#C62828` / `#F2F0EA` | `#F2F0EA` Blossom White (chest band) | `#C62828` Pressed Apple (solid) | `#2E7D4F` Moss Keeper | `4-3-3` |
| `AUR` | **Aurelia SC** | Spire diamond crest, `#16171B` / `#D4AF37` | `#16171B` Onyx Gilt (pinstripes) | `#D4AF37` Gold Leaf (solid) | `#C2185B` Ruby Vault | `4-2-3-1` |
| `TDR` | **Tidewater Rovers** | Compass octagon crest, `#B0175A` / `#F4EFE6` | `#B0175A` Coral Tide (diagonal sash) | `#E9F4F1` Sea Foam (solid) | `#C6E23A` Kelp Lime | `3-4-3` |
| `FRF` | **Frostfjord FK** | Lighthouse circle crest, `#1F3E8C` / `#F5D02B` | `#F5D02B` Midnight Sun (solid) | `#1F3E8C` Polar Night (halves) | `#21B5A4` Aurora Teal | `5-3-2` |
| `GRB` | **Granite Bay** | Dune lozenge crest, `#6E7681` / `#2EC4D6` | `#6E7681` Hewn Granite (halves) | `#2EC4D6` Lagoon (solid) | `#FF8A1F` Signal Orange | `4-4-2` |

---

## 4. Naming Availability Audit Note

- **Working Title**: `VELORA` (*Velora • Football in Motion*), bundle identifier `com.velora.football`.
- **Fictional Clubs & Stadiums**: All 16 club names (`Port Azur FC`, `Sirocco Vale`, `Atlas Bloom`, `Northmere Athletic`, `Caldera Forge`, `Veridian Crown`, `Solstice Reyes`, `Brumeux Harbor`, `Kestrel Heights`, `Ember Coast United`, `Lumen Park`, `Orchard Vale Athletic`, `Aurelia SC`, `Tidewater Rovers`, `Frostfjord FK`, `Granite Bay`) and 288 athlete names were synthesized specifically for fictional world-building without referencing FIFA, UEFA, Premier League, LaLiga, or real registered football clubs.
- **Pre-Release Gate**: Before commercial App Store publication, execute a formal USPTO / EUIPO / WIPO Nice Class 9 & Class 41 trademark clearance search on `VELORA` in all target distribution territories.
