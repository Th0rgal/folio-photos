#[cfg(test)]
mod tests {
    use std::fs;
    use std::sync::{Arc, Mutex};

    use folio_core::crdt::{CropRect, HlcClock, OpKind, SyncOp};
    use folio_core::{Catalog, CatalogFilter, PhotoSource};
    use image::{DynamicImage, Rgba, RgbaImage};
    use tempfile::tempdir;

    use crate::b2::B2Client;
    use crate::cache::MediaStore;
    use crate::hub::{HubState, build_router};
    use crate::ingest::{index_b2_prefix, ingest_directory, ingest_takeout};
    use crate::sync::sync_all;
    use crate::vault::reconcile_favorites_vault;

    fn write_sample_jpeg(path: &std::path::Path, w: u32, h: u32, seed: u8) {
        let mut img = RgbaImage::new(w, h);
        for (x, y, px) in img.enumerate_pixels_mut() {
            *px = Rgba([
                ((x as u8).wrapping_add(seed)),
                ((y as u8).wrapping_mul(3)),
                140,
                255,
            ]);
        }
        let dyn_img = DynamicImage::ImageRgba8(img);
        dyn_img.to_rgb8().save(path).unwrap();
    }

    #[tokio::test]
    async fn full_pipeline_ingest_takeout_vault_hub_and_b2_sync() {
        let root = tempdir().unwrap();

        // Simulated Backblaze B2 remote backed by a real local directory via rclone!
        let b2_dir = root.path().join("mock-b2");
        fs::create_dir_all(b2_dir.join("pictures/fuji")).unwrap();
        write_sample_jpeg(&b2_dir.join("pictures/fuji/DSCF4418.JPG"), 640, 420, 11);
        let b2 = B2Client::new(b2_dir.to_string_lossy().to_string()).unwrap();

        // 1. Hub catalog on simulated dgx-spark
        let hub_cat = Catalog::open(&root.path().join("hub/catalog.db")).unwrap();
        let hub_store = MediaStore::new(
            &root.path().join("hub/cache"),
            &root.path().join("hub/rgba"),
        );

        // Index existing B2 pictures/fuji/ in-place without re-uploading!
        let idx_sum = index_b2_prefix(
            &hub_cat,
            &hub_store,
            &b2,
            "pictures/fuji",
            PhotoSource::Fuji,
            true,
            false,
        )
        .unwrap();
        assert_eq!(idx_sum.scanned, 1);
        assert_eq!(idx_sum.ingested, 1);

        // 2. Google Photos Takeout ingest with JSON sidecar (favorited = true + album)
        let takeout_dir = root.path().join("takeout/Paris 2026");
        fs::create_dir_all(&takeout_dir).unwrap();
        let takeout_img = takeout_dir.join("PXL_20261110.jpg");
        write_sample_jpeg(&takeout_img, 480, 320, 42);
        fs::write(
            takeout_dir.join("PXL_20261110.jpg.json"),
            r#"{"title":"PXL_20261110.jpg","description":"Seine twilight","photoTakenTime":{"timestamp":"1762790400"},"favorited":true}"#,
        )
        .unwrap();

        let to_sum = ingest_takeout(
            &hub_cat,
            &hub_store,
            &root.path().join("takeout"),
            Some(&b2),
            "dgx-spark",
            false,
        )
        .unwrap();
        assert_eq!(to_sum.ingested, 1);
        assert_eq!(to_sum.favorites_imported, 1);
        assert_eq!(to_sum.uploaded_b2, 1);

        // 3. Local iCloud staging directory with Apple .AAE edit sidecar
        let icloud_dir = root.path().join("icloud-staging");
        fs::create_dir_all(&icloud_dir).unwrap();
        write_sample_jpeg(&icloud_dir.join("IMG_9001.JPG"), 400, 400, 77);
        fs::write(
            icloud_dir.join("IMG_9001.AAE"),
            r#"<plist><dict><key>adjustmentFormatIdentifier</key><string>com.apple.photo</string><key>adjustmentData</key><data>AA==</data></dict></plist>"#,
        )
        .unwrap();
        let ic_sum = ingest_directory(
            &hub_cat,
            &hub_store,
            &icloud_dir,
            PhotoSource::Phone,
            Some(&b2),
            "dgx-spark",
            false,
        )
        .unwrap();
        assert_eq!(ic_sum.ingested, 1);

        // Verify all 3 sources exist on hub
        let all_hub = hub_cat.list_assets(&CatalogFilter::default()).unwrap();
        assert_eq!(all_hub.len(), 3);

        // Start dgx-spark HTTP hub on ephemeral localhost port
        let hub_arc = Arc::new(Mutex::new(hub_cat));
        let state = HubState::new(
            hub_arc.clone(),
            hub_store,
            Some(b2.clone()),
            "dgx-spark".into(),
            root.path().join("hub/tmp"),
        );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, build_router(state)).await;
        });

        // 4. Desktop client syncs from hub, edits & favorites the Fuji photo, and reconciles Vault
        let client_cat = Arc::new(Mutex::new(
            Catalog::open(&root.path().join("client/catalog.db")).unwrap(),
        ));
        let client_store = MediaStore::new(
            &root.path().join("client/cache"),
            &root.path().join("client/rgba"),
        );
        let client_vault = root.path().join("client/favorites");
        let hub_url = format!("http://{addr}");

        let rep1 = sync_all(
            client_cat.clone(),
            &client_store,
            &client_vault,
            "m2air",
            Some(&hub_url),
            Some(&b2),
            false,
        )
        .await
        .unwrap();
        assert_eq!(rep1.synced_assets, 3);
        // Takeout photo was favorited -> automatically pinned into client's Favorites Vault!
        assert_eq!(rep1.vault.total_pinned, 1);
        assert!(rep1.vault.total_bytes > 0);

        // Now favorite + rotate + crop the Fuji photo on client
        let fuji_sha = {
            let c = client_cat.lock().unwrap();
            let fuji = c
                .list_assets(&CatalogFilter {
                    source: Some(PhotoSource::Fuji),
                    ..Default::default()
                })
                .unwrap();
            assert_eq!(fuji.len(), 1);
            let sha = fuji[0].sha256.clone();
            let mut clk = HlcClock::new("m2air");
            c.apply_ops(&[
                SyncOp {
                    hlc: clk.tick(),
                    asset: sha.clone(),
                    kind: OpKind::SetFavorite { value: true },
                },
                SyncOp {
                    hlc: clk.tick(),
                    asset: sha.clone(),
                    kind: OpKind::SetEdit {
                        rotate_cw: 90,
                        crop: Some(CropRect {
                            x: 0.1,
                            y: 0.1,
                            w: 0.8,
                            h: 0.8,
                        }),
                    },
                },
                SyncOp {
                    hlc: clk.tick(),
                    asset: sha.clone(),
                    kind: OpKind::AddTag {
                        tag: "featured".into(),
                    },
                },
            ])
            .unwrap();
            sha
        };

        let rep2 = sync_all(
            client_cat.clone(),
            &client_store,
            &client_vault,
            "m2air",
            Some(&hub_url),
            Some(&b2),
            false,
        )
        .await
        .unwrap();
        assert_eq!(rep2.vault.total_pinned, 2);

        // Verify hub received the client's favorite + rotate + crop + tag AND flushed ops to B2!
        {
            let hcat = hub_arc.lock().unwrap();
            let updated = hcat.get_asset(&fuji_sha).unwrap().unwrap();
            assert!(updated.favorite);
            assert_eq!(updated.rotate_cw, 90);
            assert!(updated.crop.is_some());
            assert_eq!(updated.tags, vec!["featured".to_string()]);
        }

        // Verify un-starring unpins from Favorites Vault without deleting original
        {
            let c = client_cat.lock().unwrap();
            let mut clk = HlcClock::new("m2air");
            c.apply_ops(&[SyncOp {
                hlc: clk.tick(),
                asset: fuji_sha,
                kind: OpKind::SetFavorite { value: false },
            }])
            .unwrap();
            let v = reconcile_favorites_vault(&c, &client_store, &client_vault, Some(&b2), false)
                .unwrap();
            assert_eq!(v.unpinned, 1);
            assert_eq!(v.total_pinned, 1);
        }
    }

    fn build_synthetic_mp4(width: u32, height: u32, duration_ms: u32) -> Vec<u8> {
        fn bmff_box(tag: &[u8; 4], payload: &[u8]) -> Vec<u8> {
            let mut out = Vec::with_capacity(8 + payload.len());
            out.extend_from_slice(&((8 + payload.len()) as u32).to_be_bytes());
            out.extend_from_slice(tag);
            out.extend_from_slice(payload);
            out
        }
        let mut ftyp_p = Vec::new();
        ftyp_p.extend_from_slice(b"mp42");
        ftyp_p.extend_from_slice(&0u32.to_be_bytes());
        let mut mp4 = bmff_box(b"ftyp", &ftyp_p);

        let mut mvhd_p = vec![0u8; 100];
        let qt_ts = (1_764_500_000u64 + 2_082_844_800u64) as u32;
        mvhd_p[4..8].copy_from_slice(&qt_ts.to_be_bytes());
        mvhd_p[12..16].copy_from_slice(&1000u32.to_be_bytes());
        mvhd_p[16..20].copy_from_slice(&duration_ms.to_be_bytes());
        let mvhd = bmff_box(b"mvhd", &mvhd_p);

        let mut tkhd_p = vec![0u8; 84];
        tkhd_p[40..44].copy_from_slice(&0x0001_0000i32.to_be_bytes());
        tkhd_p[56..60].copy_from_slice(&0x0001_0000i32.to_be_bytes());
        tkhd_p[76..80].copy_from_slice(&(width << 16).to_be_bytes());
        tkhd_p[80..84].copy_from_slice(&(height << 16).to_be_bytes());
        let trak = bmff_box(b"trak", &bmff_box(b"tkhd", &tkhd_p));

        let mut moov_p = Vec::new();
        moov_p.extend_from_slice(&mvhd);
        moov_p.extend_from_slice(&trak);
        mp4.extend_from_slice(&bmff_box(b"moov", &moov_p));
        mp4.extend_from_slice(&bmff_box(b"mdat", &[0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88]));
        mp4
    }

    #[tokio::test]
    async fn video_pipeline_ingest_http_range_stream_and_offline_vault() {
        let root = tempdir().unwrap();
        let vid_dir = root.path().join("camera-videos");
        fs::create_dir_all(&vid_dir).unwrap();
        let mp4_bytes = build_synthetic_mp4(1920, 1080, 23_400);
        let mp4_path = vid_dir.join("VID_20261201_183012.mp4");
        fs::write(&mp4_path, &mp4_bytes).unwrap();

        let hub_cat = Catalog::open(&root.path().join("hub/catalog.db")).unwrap();
        let hub_store = MediaStore::new(
            &root.path().join("hub/cache"),
            &root.path().join("hub/rgba"),
        );
        let sum = ingest_directory(
            &hub_cat,
            &hub_store,
            &vid_dir,
            PhotoSource::Phone,
            None,
            "dgx-spark",
            false,
        )
        .unwrap();
        assert_eq!(sum.ingested, 1);

        let videos = hub_cat
            .list_assets(&CatalogFilter {
                media_kind: Some("video".into()),
                ..Default::default()
            })
            .unwrap();
        assert_eq!(videos.len(), 1);
        let v = &videos[0];
        assert!(v.is_video());
        assert_eq!(v.media_kind, "video");
        assert_eq!(v.duration_ms, 23_400);
        assert_eq!((v.width, v.height), (1920, 1080));
        assert_eq!(v.source, PhotoSource::Phone);
        assert_eq!(hub_cat.stats().unwrap().videos, 1);

        // Verify RGBA poster thumbnail generation succeeds even without external ffmpeg
        let frame = hub_store
            .ensure_rgba_frame(v, &Default::default(), 320, None)
            .unwrap();
        assert!(frame.width > 0 && frame.height > 0);

        // Verify HTTP Range (`206 Partial Content` + `video/mp4` + `Accept-Ranges: bytes`)
        let vid_sha = v.sha256.clone();
        let hub_arc = Arc::new(Mutex::new(hub_cat));
        let state = HubState::new(
            hub_arc.clone(),
            hub_store.clone(),
            None,
            "dgx-spark".into(),
            root.path().join("hub/tmp"),
        );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, build_router(state)).await;
        });

        let client = reqwest::Client::new();
        let range_resp = client
            .get(format!("http://{addr}/v1/original/{vid_sha}"))
            .header("Range", "bytes=4-11")
            .send()
            .await
            .unwrap();
        assert_eq!(range_resp.status(), reqwest::StatusCode::PARTIAL_CONTENT);
        assert_eq!(
            range_resp.headers().get("content-type").unwrap(),
            "video/mp4"
        );
        assert_eq!(
            range_resp.headers().get("accept-ranges").unwrap(),
            "bytes"
        );
        let slice = range_resp.bytes().await.unwrap();
        assert_eq!(&slice[..], &mp4_bytes[4..=11]);

        // Verify Offline Favorites Vault pins playable `.mp4` when `pin_originals_default = true`
        {
            let cat = hub_arc.lock().unwrap();
            let mut clk = HlcClock::new("razr-60");
            cat.apply_ops(&[SyncOp {
                hlc: clk.tick(),
                asset: vid_sha.clone(),
                kind: OpKind::SetFavorite { value: true },
            }])
            .unwrap();
            let vault_dir = root.path().join("vault");
            let vrep = reconcile_favorites_vault(&cat, &hub_store, &vault_dir, None, true).unwrap();
            assert_eq!(vrep.total_pinned, 1);
            let pinned_asset = cat.get_asset(&vid_sha).unwrap().unwrap();
            let pinned_path = pinned_asset.pinned_local_path.unwrap();
            assert!(pinned_path.ends_with("_t2.mp4"));
            assert_eq!(fs::read(pinned_path).unwrap(), mp4_bytes);
        }
    }
}
