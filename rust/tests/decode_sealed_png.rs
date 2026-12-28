use std::{io::Cursor, path::PathBuf, sync::OnceLock};

/// Build a real two-generation C2PA PNG using the SDK's media and test key.
/// An explicitly supplied fixture remains supported; missing overrides fail.
fn sealed_png_bytes() -> &'static Vec<u8> {
    static FIXTURE: OnceLock<Vec<u8>> = OnceLock::new();
    FIXTURE.get_or_init(|| {
        if let Ok(path) = std::env::var("SEALED_PNG") {
            return std::fs::read(&path).unwrap_or_else(|e| panic!("read {path}: {e}"));
        }
        let fixtures = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../../forks/c2pa-rs/sdk/tests/fixtures");
        let signer = c2pa::create_signer::from_files(
            fixtures.join("certs/es256.pub"),
            fixtures.join("certs/es256.pem"),
            c2pa::SigningAlg::Es256,
            None,
        )
        .expect("SDK fixture signer");
        let png = std::fs::read(fixtures.join("sample1.png")).expect("SDK PNG fixture");
        let mut original = c2pa::Builder::default();
        original.set_intent(c2pa::BuilderIntent::Create(
            c2pa::DigitalSourceType::DigitalCapture,
        ));
        let mut signed_original = Cursor::new(Vec::new());
        original
            .sign(
                signer.as_ref(),
                "image/png",
                &mut Cursor::new(png),
                &mut signed_original,
            )
            .expect("sign original PNG");
        let mut seal = c2pa::Builder::default();
        seal.set_intent(c2pa::BuilderIntent::Edit);
        signed_original.set_position(0);
        let mut sealed = Cursor::new(Vec::new());
        seal.sign(
            signer.as_ref(),
            "image/png",
            &mut signed_original,
            &mut sealed,
        )
        .expect("sign PNG with original as parent");
        sealed.into_inner()
    })
}

#[test]
fn decode_local_sealed_png_fixture() {
    let bytes = sealed_png_bytes();
    let reader = c2pa::Reader::default()
        .with_stream("image/png", Cursor::new(&bytes))
        .expect("reader");
    let json = reader.json();
    assert!(
        json.contains("manifests"),
        "json: {}...",
        &json[..200.min(json.len())]
    );
    let v: serde_json::Value = serde_json::from_str(&json).unwrap();
    let count = v
        .get("manifests")
        .and_then(|m| m.as_object())
        .map(|m| m.len())
        .unwrap_or(0);
    assert!(count > 1, "manifest count {count}");
}

#[test]
fn print_validation_status_for_sealed_fixture() {
    let bytes = sealed_png_bytes();
    let mime = "image/png";
    let reader = c2pa::Reader::default()
        .with_stream(mime, Cursor::new(&bytes))
        .expect("reader");
    let v: serde_json::Value = serde_json::from_str(&reader.json()).unwrap();

    let active = v
        .get("active_manifest")
        .and_then(|x| x.as_str())
        .expect("sealed fixture must report an active_manifest");
    assert!(
        !active.is_empty(),
        "active_manifest label must not be empty"
    );

    let manifests = v
        .get("manifests")
        .and_then(|x| x.as_object())
        .expect("sealed fixture must include a manifests object");
    assert!(
        manifests.len() >= 2,
        "expected at least 2 manifests (original + edit), got {}",
        manifests.len()
    );
    assert!(
        manifests.contains_key(active),
        "active_manifest {active} must exist in manifests map"
    );

    // Without a configured trust list, the SDK test certificate produces only
    // signingCredential.untrusted (or trusted if overridden via SEALED_PNG).
    // Any integrity or signature mismatch must fail the test.
    const ALLOWED_STATUS_CODES: &[&str] =
        &["signingCredential.untrusted", "signingCredential.trusted"];
    let statuses = v
        .get("validation_status")
        .and_then(|x| x.as_array())
        .expect("store validation_status must be present as an array");
    assert!(
        !statuses.is_empty(),
        "expected at least one validation_status entry on unsigned-trust fixture"
    );
    for entry in statuses {
        let code = entry
            .get("code")
            .and_then(|c| c.as_str())
            .expect("each validation_status entry must carry a string code");
        assert!(
            ALLOWED_STATUS_CODES.contains(&code),
            "unexpected store validation_status code: {code} ({entry})"
        );
    }

    for (label, man) in manifests {
        if let Some(st) = man.get("validation_status").and_then(|x| x.as_array()) {
            for entry in st {
                let code = entry
                    .get("code")
                    .and_then(|c| c.as_str())
                    .expect("manifest validation_status entry must carry a string code");
                assert!(
                    ALLOWED_STATUS_CODES.contains(&code),
                    "unexpected validation_status code in manifest {label}: {code} ({entry})"
                );
            }
        }
    }
}

#[test]
fn inspect_assertion_data_shapes_in_sealed_fixture() {
    let bytes = sealed_png_bytes();
    let reader = c2pa::Reader::default()
        .with_stream("image/png", Cursor::new(&bytes))
        .expect("reader");
    let v: serde_json::Value = serde_json::from_str(&reader.json()).unwrap();
    let manifests = v
        .get("manifests")
        .and_then(|m| m.as_object())
        .expect("sealed fixture must include a manifests object");
    assert!(
        manifests.len() >= 2,
        "expected at least 2 manifests, got {}",
        manifests.len()
    );

    let mut action_assertion_manifests = 0usize;
    for (label, manifest) in manifests {
        let assertions = manifest
            .get("assertions")
            .and_then(|a| a.as_array())
            .unwrap_or_else(|| panic!("manifest {label} missing assertions array"));
        assert!(
            !assertions.is_empty(),
            "manifest {label} must contain at least one assertion"
        );
        let mut saw_actions = false;
        for (i, a) in assertions.iter().enumerate() {
            let al = a
                .get("label")
                .and_then(|l| l.as_str())
                .unwrap_or_else(|| panic!("manifest {label} assertion[{i}] missing label"));
            assert!(
                !al.is_empty(),
                "manifest {label} assertion[{i}] label must not be empty"
            );
            let data = a
                .get("data")
                .unwrap_or_else(|| panic!("manifest {label} assertion[{i}] ({al}) missing data"));
            assert!(
                !data.is_null(),
                "manifest {label} assertion[{i}] ({al}) data must not be null"
            );
            if al.starts_with("c2pa.actions") {
                assert!(
                    data.is_object(),
                    "manifest {label} assertion {al} must decode as a JSON object, got {data:?}"
                );
                saw_actions = true;
            }
        }
        if saw_actions {
            action_assertion_manifests += 1;
        }
    }
    assert_eq!(
        action_assertion_manifests,
        manifests.len(),
        "every manifest in the two-generation fixture must carry a c2pa.actions* assertion"
    );
}
