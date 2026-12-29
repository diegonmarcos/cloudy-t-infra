# Storage and NAS design (#2473)

Status: design only, dated 2026-12-29. Nothing is provisioned or bought. A NAS needs the owner's approval of one option in section 9.
Source of truth: `1_cloud-configs/src/inputs/storage.json` (schema `fleet-storage/v1`). Guard: `9_others/test/test_storage_declaration.py`.
This document explains the choices; per-unit facts (capacity, redundancy, backup, exposure, decision, cost) live only in the declaration.

## 1. Where storage stands
No NAS exists. Shared storage is OCI Object Storage (about 455 GB, of which `my-photos` is 438 GB) and Google Drive. Host storage is the cloud VM
disks and their Docker volumes. The OCI storage bill for December 2026 (month to date) is EUR 9.13 objects plus EUR 5.48 block volumes.

Gaps found while classifying (none is changed by this design):
- `my-photos` has no second copy and versioning is disabled.
- `stalwart_stalwart_data`, the only mailbox store, declares `backup.enabled` but no Dagu job reads it. Since then `ops_backup-mail` (#2235) archives it daily to Google Drive, encrypted.
- `cloud-backups-media` (Archive) is empty; the media job writes to `cloud-backups-binaries-medias`.
- Bucket `paca` exists live and is declared nowhere.
- The oci-apps boot volume is 88 percent full.

## 2. Hardware (blueprint L0)
| | Small (option C) | Blueprint (option D) |
|---|---|---|
| CPU / RAM | Intel N100 or N305, 16 GB | x86 4 cores or more, 32 GB |
| Boot | 128-256 GB SSD | same |
| Bulk | 2 x 8 TB NAS HDD | 4 x 12 TB NAS HDD |
| Fast | 1 x 1 TB NVMe | 1 x 2 TB NVMe |
| Estimate | EUR 600-800 | EUR 1400-1900 |

Prices are unquoted estimates. Both assume a location with mains power and a LAN at the owner's home; no such site is declared.

## 3. Operating system (L1)
TrueNAS SCALE: ZFS, snapshots, replication, SMB/NFS/iSCSI and Docker apps in one maintained system. OpenMediaVault only if the box is low-power
ARM or has under 8 GB of RAM. TrueNAS is configured in its own UI, so the exported configuration file is versioned with the fleet (encrypted, as it holds secrets).

## 4. Pools, datasets, snapshots (L2, L3)
- `tank` (HDD): 2-disk mirror (small) or RAIDZ2 (four disks). `compression=lz4`, monthly scrub, SMART tests.
- `flash` (NVMe): containers, application databases, caches. Single disk, replicated to `tank` nightly.
- Datasets: `tank/documents`, `tank/photos`, `tank/media`, `tank/backups`, `tank/surveillance`, `tank/s3-buckets`; zvol `tank/pc-iscsi`.
- Snapshots: hourly kept 24, daily 30, weekly 8, monthly 12; `tank/media` daily 7 only; `tank/surveillance` none.
- Snapshots and RAID are not backups; section 8 is.

## 5. Exports (L4) and remote access (L6)
SMB for desktops and phones, NFS for Linux hosts, iSCSI for one initiator. All bind to the WireGuard mesh address only; nothing is published on the LAN
or the internet. The NAS joins `mesh.json` as a peer (follow-up).

Constraint: the mesh is hub-and-spoke (`direct_spoke_peers: false`), so a LAN client would reach the NAS through the hub in Marseille, at internet
speed. Before buying, the follow-up must declare a direct LAN peer path for the NAS, or the NAS is only useful as a backup target.

## 6. MinIO or OCI buckets, per use
| Use | Choice |
|---|---|
| Off-host VM backups (db, media, evidence, gitea) | OCI: the copy must be outside the fleet and the home |
| PhotoPrism originals | OCI today; `tank/photos` primary with `my-photos` as offsite copy after a NAS |
| S3 for LAN producers | S3 service on the NAS. The blueprint names MinIO; check its community edition is still maintained before choosing it (Garage and SeaweedFS are the alternatives) |

## 7. Applications (L5)
| App | Placement |
|---|---|
| PhotoPrism | stays on oci-apps; Immich is not added while PhotoPrism covers the library |
| Syncthing | NAS; preferred over Nextcloud (no database) |
| Jellyfin | NAS only |
| Frigate | NAS only; needs cameras and an accelerator |
| restic | existing Dagu engine; the NAS joins it |
| FileBrowser | declared on oci-apps, not deployed |

## 8. Offsite backup of the NAS
restic from the NAS to a new OCI bucket (to be added to `vps_oci` terraform, Infrequent Access tier), over the mesh, run by the existing Dagu:
`tank/documents` and `tank/backups` nightly, `tank/photos` to the photo copy. `tank/media` and `tank/surveillance` are not copied.
Retention 7 daily, 4 weekly, 6 monthly, as today. Archive tier is not used for restic repositories: restic must read them without a restore step.

## 9. Cost options (for approval)
List prices used (EUR per GB-month): Standard 0.0233, Infrequent Access 0.0093, Archive 0.0024. Estimates, not quotes.

| Option | Upfront | Per month | Note |
|---|---|---|---|
| A. Stay as today | 0 | 14.6 (billed) | photos have no second copy |
| B. Photos on Infrequent Access plus an Archive second copy (recommended) | 0 | about 11 | adds the copy; same account and region; retrieval fees on re-reads |
| C. Small NAS plus offsite | about 700 | about 15.5 | power 4.5, offsite 5, cloud VM disks 5.5 |
| D. Blueprint NAS plus offsite | about 1600 | about 18.5 | power 8, offsite 5, cloud VM disks 5.5 |

At the current size a NAS does not pay back. Revisit when shared data passes about 2 TB, or when local media, cameras or LAN-speed storage are wanted.
Option B changes storage tiers, so it also needs approval.
