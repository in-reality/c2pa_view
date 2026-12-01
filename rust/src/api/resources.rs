//! Domain-neutral embedded binary reads. No thumbnail hydration or URL fetching.
use c2pa::{Context, Reader};
use sha2::{Digest, Sha256};
use std::io::Cursor;

const RESOURCE_BYTES: u64 = 32 * 1024 * 1024;
const INPUT_BYTES: usize = 128 * 1024 * 1024;

/// Resolution and current validation remain independent. A resolved payload alone
/// establishes neither signature validity nor issuer trust. JSON is UTF-8 metadata;
/// `bytes` always crosses FRB as binary, including on WASM.
#[derive(Debug)]
pub struct EmbeddedResourceRead {
    /// Payload lookup outcome, independent of current validation.
    pub resolution: String,
    /// Admitted encoded bytes; empty on any resolution failure.
    pub bytes: Vec<u8>,
    /// SHA-256 of this exact immutable input.
    pub input_sha256: Vec<u8>,
    /// Bounded UTF-8 current SDK checks; no recorded/trusted-summary reuse.
    pub current_validation_json: Vec<u8>,
}

/// Read one explicitly claim-local resource from these exact immutable asset bytes.
/// The caller supplies signed-descriptor payload identity and an independently held
/// input identity. Only local databox/assertion JUMBF identifiers are admitted.
/// A bounded SDK stream provides the payload after metadata size admission.
pub async fn read_embedded_resource(
    file_bytes: Vec<u8>,
    format: String,
    expected_input_sha256: Vec<u8>,
    manifest_label: String,
    identifier: String,
    expected_payload_sha256: Vec<u8>,
    max_bytes: u32,
    trust_anchors_pem: Option<String>,
    timestamp_trust_anchors_pem: Option<String>,
    allowed_list_pem: Option<String>,
) -> Result<EmbeddedResourceRead, String> {
    if file_bytes.len() > INPUT_BYTES || max_bytes == 0 || u64::from(max_bytes) > RESOURCE_BYTES {
        return Err("resource_limit".into());
    }
    let input_sha256 = Sha256::digest(&file_bytes).to_vec();
    let mut result = EmbeddedResourceRead {
        resolution: "invalid_reference".into(),
        bytes: vec![],
        input_sha256,
        current_validation_json: vec![],
    };
    if expected_input_sha256.len() != 32 || result.input_sha256 != expected_input_sha256 {
        result.resolution = "input_mismatch".into();
        return Ok(result);
    }
    if expected_payload_sha256.len() != 32 || !local_identifier(&manifest_label, &identifier) {
        return Ok(result);
    }
    // SDK deferred databox lookup defaults relative URIs to the active claim.
    // Bind the relative spelling to the explicitly selected containing claim.
    let identifier = if identifier.starts_with("self#jumbf=/") {
        identifier
    } else {
        format!(
            "self#jumbf=/c2pa/{manifest_label}/{}",
            &identifier["self#jumbf=".len()..]
        )
    };
    let mut settings = super::c2pa::trust_validation_settings(
        trust_anchors_pem.as_deref().unwrap_or_default(),
        allowed_list_pem.as_deref(),
        timestamp_trust_anchors_pem.as_deref(),
    )?;
    settings = settings.with_json(r#"{"verify":{"verify_after_reading":true,"remote_manifest_fetch":false,"ocsp_fetch":false}}"#)
        .map_err(|_| "resource_settings")?;
    let context = Context::new()
        .with_settings(settings)
        .map_err(|_| "resource_context")?;
    let reader = match Reader::from_context(context).with_stream(&format, Cursor::new(file_bytes)) {
        Ok(reader) => reader,
        Err(c2pa::Error::JumbfNotFound) => {
            result.resolution = "missing".into();
            return Ok(result);
        }
        Err(_) => {
            result.resolution = "invalid_asset".into();
            return Ok(result);
        }
    };
    // Bound validation serialization independently of SDK input parsing. Never
    // turn unavailable/truncated checks into a successful validation summary.
    if let Some(statuses) = reader.current_validation_status() {
        let text_bytes: usize = statuses
            .iter()
            .take(1025)
            .map(|s| {
                s.code()
                    .len()
                    .saturating_add(s.url().map_or(0, str::len))
                    .saturating_add(s.ingredient_uri().map_or(0, str::len))
            })
            .sum();
        if statuses.len() > 1024 || text_bytes > 128 * 1024 {
            result.resolution = "validation_limit".into();
            return Ok(result);
        }
    }
    // Current checks are kept separate from recorded ingredient/legacy statuses.
    result.current_validation_json =
        serde_json::to_vec(&reader.current_validation_status().map(|statuses| {
            statuses.iter().map(|status| serde_json::json!({
            "code":status.code(), "url":status.url(), "ingredient_uri":status.ingredient_uri(),
            "kind":match status.kind() {
                c2pa::status_tracker::LogKind::Success => "success",
                c2pa::status_tracker::LogKind::Informational => "informational",
                c2pa::status_tracker::LogKind::Failure => "failure",
            }
        })).collect::<Vec<_>>()
        }))
        .map_err(|_| "resource_validation")?;
    let Some(manifest) = reader.manifests().get(&manifest_label) else {
        result.resolution = "missing_claim".into();
        return Ok(result);
    };
    // Only the selected manifest's own resources. Never ingredient fallback or
    // Reader::resource_to_stream's whole-manifest flattening fallback.
    let resources = manifest.resources();
    let length = match resources.resource_len(&identifier) {
        Ok(length) => length,
        Err(_) => {
            result.resolution = "missing".into();
            return Ok(result);
        }
    };
    if length > u64::from(max_bytes) {
        result.resolution = "limit".into();
        return Ok(result);
    }
    let mut sink = super::c2pa::PreviewWriter {
        cursor: Cursor::new(Vec::new()),
        limit: max_bytes as usize,
        exceeded: false,
    };
    if resources.write_stream(&identifier, &mut sink).is_err() || sink.exceeded {
        result.resolution = if sink.exceeded {
            "limit"
        } else {
            "invalid_resource"
        }
        .into();
        return Ok(result);
    }
    let bytes = sink.cursor.into_inner();
    if bytes.len() as u64 != length || Sha256::digest(&bytes).as_slice() != expected_payload_sha256
    {
        result.resolution = "payload_mismatch".into();
        return Ok(result);
    }
    result.resolution = "resolved".into();
    result.bytes = bytes;
    Ok(result)
}

fn local_identifier(label: &str, id: &str) -> bool {
    if label.is_empty()
        || label.len() > 256
        || label
            .chars()
            .any(|c| c.is_whitespace() || "/#\\".contains(c))
    {
        return false;
    }
    let relative = id.strip_prefix("self#jumbf=");
    let prefix = format!("/c2pa/{label}/");
    let tail = relative.and_then(|r| {
        if r.starts_with('/') {
            r.strip_prefix(&prefix)
        } else {
            Some(r)
        }
    });
    let path = tail.and_then(|r| {
        r.strip_prefix("c2pa.databoxes/")
            .or_else(|| r.strip_prefix("c2pa.assertions/"))
    });
    path.is_some_and(|p| {
        !p.is_empty()
            && p.len() <= 256
            && !p.contains("..")
            && p.chars()
                .all(|c| c.is_ascii_alphanumeric() || "._-".contains(c))
    })
}

/// One authenticated active assertion and its bounded claim-local binary payloads.
/// A failed/unsupported result never contains payloads or an admitted assertion.
#[derive(Debug)]
pub struct AssertionResourcesRead {
    pub resolution: String,
    pub manifest_label: String,
    pub assertion_json: Vec<u8>,
    pub input_sha256: Vec<u8>,
    pub current_validation_json: Vec<u8>,
    pub resources: Vec<Vec<u8>>,
}

/// Read one active assertion and a bounded collection of resource bindings in it.
/// Collection and binding JSON pointers are caller-selected; this generic reader
/// knows no private assertion labels, editorial eligibility or product trust.
/// Each binding contains resource.identifier, hashed_uri, payload_sha256 and
/// byte_length. One SDK Reader authenticates the assertion and exact asset;
/// SDK salted-reference resolution and payload identity are independent checks.
pub async fn read_assertion_resources(
    file_bytes: Vec<u8>,
    format: String,
    expected_input_sha256: Vec<u8>,
    assertion_label: String,
    collection_pointer: String,
    binding_pointer: String,
    trust_anchors_pem: Option<String>,
    timestamp_trust_anchors_pem: Option<String>,
    allowed_list_pem: Option<String>,
) -> Result<AssertionResourcesRead, String> {
    let mut out = AssertionResourcesRead {
        resolution: "unsupported".into(),
        manifest_label: String::new(),
        assertion_json: vec![],
        input_sha256: vec![],
        current_validation_json: vec![],
        resources: vec![],
    };
    if file_bytes.is_empty()
        || file_bytes.len() > INPUT_BYTES
        || assertion_label.is_empty()
        || assertion_label.len() > 256
        || collection_pointer.len() > 256
        || binding_pointer.len() > 256
    {
        return Err("resource_limit".into());
    }
    out.input_sha256 = Sha256::digest(&file_bytes).to_vec();
    if expected_input_sha256.len() != 32 || out.input_sha256 != expected_input_sha256 {
        out.resolution = "input_mismatch".into();
        return Ok(out);
    }
    #[cfg(feature = "claim-resource-binding")]
    {
        if let Err(reason) = resolve_assertion_resources(
            &file_bytes,
            &format,
            &assertion_label,
            &collection_pointer,
            &binding_pointer,
            trust_anchors_pem.as_deref(),
            timestamp_trust_anchors_pem.as_deref(),
            allowed_list_pem.as_deref(),
            &mut out,
        ) {
            out.resolution = reason.into();
            out.assertion_json.clear();
            out.resources.clear();
        }
    }
    #[cfg(not(feature = "claim-resource-binding"))]
    let _ = (
        format,
        assertion_label,
        collection_pointer,
        binding_pointer,
        trust_anchors_pem,
        timestamp_trust_anchors_pem,
        allowed_list_pem,
    );
    Ok(out)
}

#[cfg(feature = "claim-resource-binding")]
fn resolve_assertion_resources(
    file_bytes: &[u8],
    format: &str,
    assertion_label: &str,
    collection_pointer: &str,
    binding_pointer: &str,
    anchors: Option<&str>,
    tsa: Option<&str>,
    allowed: Option<&str>,
    out: &mut AssertionResourcesRead,
) -> Result<(), &'static str> {
    use c2pa::status_tracker::LogKind;
    use serde_json::Value;
    let settings = super::c2pa::trust_validation_settings(anchors.unwrap_or_default(), allowed, tsa)
        .map_err(|_| "resource_settings")?
        .with_json(r#"{"verify":{"verify_after_reading":true,"remote_manifest_fetch":false,"ocsp_fetch":false}}"#)
        .map_err(|_| "resource_settings")?;
    let context = Context::new()
        .with_settings(settings)
        .map_err(|_| "resource_context")?;
    let reader = Reader::from_context(context)
        .with_stream(format, Cursor::new(file_bytes))
        .map_err(|_| "invalid_asset")?;
    let statuses = reader
        .current_validation_status()
        .ok_or("validation_unavailable")?;
    if statuses.len() > 1024
        || statuses
            .iter()
            .map(|s| {
                s.code().len()
                    + s.url().map_or(0, str::len)
                    + s.ingredient_uri().map_or(0, str::len)
            })
            .sum::<usize>()
            > 128 * 1024
    {
        return Err("validation_limit");
    }
    out.current_validation_json = serde_json::to_vec(
        &statuses
            .iter()
            .map(|s| {
                serde_json::json!({
                    "code":s.code(), "url":s.url(), "ingredient_uri":s.ingredient_uri(),
                    "kind": match s.kind() { LogKind::Success => "success",
                        LogKind::Informational => "informational", LogKind::Failure => "failure" }
                })
            })
            .collect::<Vec<_>>(),
    )
    .map_err(|_| "validation_limit")?;
    let label = reader.active_label().ok_or("missing_claim")?;
    let signature_uri = format!("self#jumbf=/c2pa/{label}/c2pa.signature");
    if statuses.iter().any(|s| *s.kind() == LogKind::Failure)
        || !statuses.iter().any(|s| {
            s.code() == "claimSignature.validated"
                && *s.kind() == LogKind::Success
                && s.url() == Some(signature_uri.as_str())
        })
        || reader
            .selected_asset_binding(label)
            .map_err(|_| "binding_unavailable")?
            .validation
            != c2pa::AssetBindingValidation::Passed
    {
        return Err("validation_failed");
    }
    let manifest = reader.active_manifest().ok_or("missing_claim")?;
    if manifest
        .assertions()
        .iter()
        .filter(|a| a.label() == assertion_label)
        .count()
        != 1
    {
        return Err("ambiguous_assertion");
    }
    let assertion_uri = format!("self#jumbf=/c2pa/{label}/c2pa.assertions/{assertion_label}");
    if !manifest
        .assertion_references()
        .any(|r| r.url() == assertion_uri)
    {
        return Err("unsigned_assertion");
    }
    let assertion: Value = manifest
        .find_assertion(assertion_label)
        .map_err(|_| "missing_assertion")?;
    let assertion_json = serde_json::to_vec(&assertion).map_err(|_| "invalid_assertion")?;
    if assertion_json.len() > 64 * 1024 {
        return Err("metadata_limit");
    }
    let bindings = assertion
        .pointer(collection_pointer)
        .and_then(Value::as_array)
        .ok_or("invalid_collection")?;
    if bindings.is_empty() || bindings.len() > 8 {
        return Err("resource_limit");
    }
    let mut total = 0u64;
    let mut admitted = Vec::new();
    for item in bindings {
        let binding = item.pointer(binding_pointer).ok_or("invalid_reference")?;
        if binding["manifest_label"].as_str() != Some(label) {
            return Err("invalid_reference");
        }
        let id = binding["resource"]["identifier"]
            .as_str()
            .ok_or("invalid_reference")?;
        if !local_identifier(label, id) || !id.contains("c2pa.databoxes/") {
            return Err("invalid_reference");
        }
        let reference: c2pa::HashedUri = serde_json::from_value(binding["hashed_uri"].clone())
            .map_err(|_| "invalid_reference")?;
        if reference.url() != id
            || reference.alg().as_deref() != Some("sha256")
            || reference.hash().len() != 32
        {
            return Err("invalid_reference");
        }
        let length = binding["byte_length"].as_u64().ok_or("resource_limit")?;
        total = total.checked_add(length).ok_or("resource_limit")?;
        if length == 0 || length > RESOURCE_BYTES || total > RESOURCE_BYTES {
            return Err("resource_limit");
        }
        let expected: Vec<u8> = serde_json::from_value(binding["payload_sha256"].clone())
            .map_err(|_| "invalid_digest")?;
        if expected.len() != 32 {
            return Err("invalid_digest");
        }
        // SDK compares the caller's exact salted hash before any payload copy.
        if reader
            .resource_reference_len(label, &reference)
            .map_err(|_| "reference_mismatch")?
            != length
        {
            return Err("length_mismatch");
        }
        let absolute = if id.starts_with("self#jumbf=/") {
            id.to_owned()
        } else {
            format!("self#jumbf=/c2pa/{label}/{}", &id["self#jumbf=".len()..])
        };
        if manifest
            .resources()
            .resource_len(&absolute)
            .map_err(|_| "missing_resource")?
            != length
        {
            return Err("length_mismatch");
        }
        let mut sink = super::c2pa::PreviewWriter {
            cursor: Cursor::new(Vec::new()),
            limit: length as usize,
            exceeded: false,
        };
        manifest
            .resources()
            .write_stream(&absolute, &mut sink)
            .map_err(|_| "invalid_resource")?;
        let bytes = sink.cursor.into_inner();
        if sink.exceeded
            || bytes.len() as u64 != length
            || Sha256::digest(&bytes).as_slice() != expected
        {
            return Err("payload_mismatch");
        }
        admitted.push(bytes);
    }
    out.resolution = "resolved".into();
    out.manifest_label = label.into();
    out.assertion_json = assertion_json;
    out.resources = admitted;
    Ok(())
}

#[cfg(all(test, feature = "claim-resource-binding"))]
mod tests {
    use super::*;
    use c2pa::{Builder, Context, SigningAlg};
    use serde_json::{json, Value};
    fn signed(mutate: impl FnOnce(&mut Value)) -> (Vec<u8>, String) {
        signed_assertion("org.example.resources", &[1, 2, 3], mutate)
    }
    fn signed_assertion(
        assertion_label: &str,
        payload: &[u8],
        mutate: impl FnOnce(&mut Value),
    ) -> (Vec<u8>, String) {
        let context = Context::new()
            .with_settings(json!({
                "verify":{"verify_after_sign":false}, "builder":{"thumbnail":{"enabled":false}}
            }))
            .unwrap();
        let mut builder = Builder::from_context(context);
        builder.set_intent(c2pa::BuilderIntent::Create(c2pa::DigitalSourceType::Empty));
        let reference = builder.add_databox("image/png", payload.to_vec()).unwrap();
        let label = builder.definition.label.clone().unwrap();
        let mut document = json!({"items":[{"binding":{
            "manifest_label":label, "resource":{"identifier":reference.url(),"format":"image/png"},
            "hashed_uri":reference,"payload_sha256":Sha256::digest(payload).to_vec(),"byte_length":payload.len()
        }}]});
        mutate(&mut document);
        builder
            .add_created_assertion(assertion_label, &document)
            .unwrap();
        let certs = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../../forks/c2pa-rs/sdk/tests/fixtures/certs");
        let cert = std::fs::read_to_string(certs.join("es256.pub")).unwrap();
        let key = std::fs::read(certs.join("es256.pem")).unwrap();
        let signer =
            c2pa::create_signer::from_keys(cert.as_bytes(), &key, SigningAlg::Es256, None).unwrap();
        let mut dest = Cursor::new(Vec::new());
        builder
            .sign(
                signer.as_ref(),
                "image/png",
                &mut Cursor::new(include_bytes!("../../tests/fixtures/preview.png")),
                &mut dest,
            )
            .unwrap();
        (dest.into_inner(), cert)
    }
    fn read(bytes: Vec<u8>, cert: String) -> AssertionResourcesRead {
        let fingerprint = Sha256::digest(&bytes).to_vec();
        pollster::block_on(read_assertion_resources(
            bytes,
            "image/png".into(),
            fingerprint,
            "org.example.resources".into(),
            "/items".into(),
            "/binding".into(),
            None,
            None,
            Some(cert),
        ))
        .unwrap()
    }
    #[test]
    fn authenticated_resource_batch_binds_salted_reference_digest_length_and_asset() {
        let (bytes, cert) = signed(|_| {});
        let clean = read(bytes.clone(), cert.clone());
        assert_eq!(
            clean.resolution,
            "resolved",
            "{}",
            String::from_utf8_lossy(&clean.current_validation_json)
        );
        assert_eq!(clean.resources, [vec![1, 2, 3]]);
        if let Some(path) = std::env::var_os("T2534_FIXTURE_DIR") {
            let dir = std::path::PathBuf::from(path);
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(dir.join("resources.png"), &bytes).unwrap();
            std::fs::write(dir.join("allowed.pem"), &cert).unwrap();
        }
        for (mutate, reason) in [
            (0, "reference_mismatch"),
            (1, "payload_mismatch"),
            (2, "length_mismatch"),
            (3, "resource_limit"),
            (4, "invalid_reference"),
        ] {
            let (bytes, cert) = signed(|d| {
                let b = &mut d["items"][0]["binding"];
                match mutate {
                    0 => b["hashed_uri"]["hash"] = json!(vec![0; 32]),
                    1 => b["payload_sha256"] = json!(vec![0; 32]),
                    2 => b["byte_length"] = json!(4),
                    3 => b["byte_length"] = json!(RESOURCE_BYTES + 1),
                    _ => b["manifest_label"] = json!("other"),
                }
            });
            if let Some(path) = std::env::var_os("T2534_FIXTURE_DIR") {
                std::fs::write(
                    std::path::PathBuf::from(path).join(format!("{reason}.png")),
                    &bytes,
                )
                .unwrap();
            }
            let bad = read(bytes, cert);
            assert_eq!(bad.resolution, reason);
            assert!(bad.resources.is_empty());
            assert!(bad.assertion_json.is_empty());
        }
        let mut altered = bytes;
        let at = altered.windows(4).position(|w| w == b"IDAT").unwrap() + 6;
        altered[at] ^= 1;
        if let Some(path) = std::env::var_os("T2534_FIXTURE_DIR") {
            std::fs::write(
                std::path::PathBuf::from(path).join("validation_failed.png"),
                &altered,
            )
            .unwrap();
        }
        let bad = read(altered, cert);
        assert_eq!(bad.resolution, "validation_failed");
        assert!(bad.resources.is_empty());
    }

    #[test]
    fn signed_overlay_fixture_binds_real_png_recovery() {
        let png = include_bytes!("../../tests/fixtures/preview.png");
        for (name, corrupt_reference) in [("resolved", false), ("reference_mismatch", true)] {
            let (bytes, cert) =
                signed_assertion("io.inreality.overlay_recovery", png, |document| {
                    let mut binding = document["items"][0]["binding"].take();
                    let label = binding["manifest_label"].clone();
                    if corrupt_reference {
                        binding["hashed_uri"]["hash"] = json!(vec![0; 32]);
                    }
                    let rect = json!({"x":0,"y":0,"width":2,"height":2});
                    *document = json!({
                        "version":1,"mode":"all-overlays","manifest_label":label,
                        "output":{"kind":"image","mime":"image/png","canvas":{
                            "coded_width":2,"coded_height":2,"clean_aperture":rect,
                            "display_width":2,"display_height":2,"quarter_turns":0,
                            "flip_h":false,"flip_v":false,"pixel_aspect_num":1,
                            "pixel_aspect_den":1,"colour":"srgb_rgba8","icc":null
                        }},
                        "patches":[{"id":"patch","coded_width":2,"coded_height":2,
                            "source_rect":rect,"display_rect":rect,"video":null,"resource":binding}]
                    });
                });
            let read = pollster::block_on(read_assertion_resources(
                bytes.clone(),
                "image/png".into(),
                Sha256::digest(&bytes).to_vec(),
                "io.inreality.overlay_recovery".into(),
                "/patches".into(),
                "/resource".into(),
                None,
                None,
                Some(cert.clone()),
            ))
            .unwrap();
            assert_eq!(read.resolution, name);
            if !corrupt_reference {
                assert_eq!(read.resources, [png.to_vec()]);
            }
            if let Some(path) = std::env::var_os("T2534_OVERLAY_FIXTURE_DIR") {
                let dir = std::path::PathBuf::from(path);
                std::fs::create_dir_all(&dir).unwrap();
                std::fs::write(dir.join(format!("{name}.png")), &bytes).unwrap();
                std::fs::write(dir.join("allowed.pem"), &cert).unwrap();
                if !corrupt_reference {
                    let mut altered = bytes;
                    // The embedded patch also has an IDAT. Alter the main PNG.
                    let at = altered.windows(4).rposition(|w| w == b"IDAT").unwrap() + 6;
                    altered[at] ^= 1;
                    std::fs::write(dir.join("validation_failed.png"), altered).unwrap();
                }
            }
        }
    }
}
