//! Provider catalog types and the pure functions that apply a catalog to a model list.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `packages/provider-core/src/server/ModelCatalog.ts` (`classifyCatalogModels`,
//! `applyCatalogDefault`, `applyModelCatalog`, `catalogServerModel`) and
//! `packages/shared/src/model.ts` (`codexModelFamily`).

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::manifest::ModelStatus;

#[derive(Debug, Clone, PartialEq)]
pub struct ProviderCatalogModel {
    pub slug: String,
    pub name: String,
    pub short_name: Option<String>,
    pub sub_provider: Option<String>,
    pub aliases: Option<Vec<String>>,
    pub status: ModelStatus,
    pub badge_new: bool,
    pub capabilities: Option<Value>,
    pub adapter: Option<Value>,
    pub profile_adapter: Option<Value>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ProviderCatalog {
    pub models: Vec<ProviderCatalogModel>,
    pub default_chat_model: Option<String>,
}

/// A model as a client lists it (from the CLI), annotated by the catalog.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServerModel {
    pub slug: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub aliases: Option<Vec<String>>,
    #[serde(default)]
    pub is_custom: bool,
    #[serde(default)]
    pub is_default: bool,
    #[serde(default)]
    pub is_legacy: bool,
    #[serde(default)]
    pub badge_new: bool,
}

/// Maps a model slug to the family its catalog entry is listed under.
pub type FamilyFn = fn(&str) -> String;

pub fn codex_model_family(slug: &str) -> String {
    match slug.strip_prefix("openai.") {
        Some(rest) if slug.starts_with("openai.gpt-") => rest.to_string(),
        _ => slug.to_string(),
    }
}

fn family_of(matching: Option<FamilyFn>, slug: &str) -> String {
    matching.map_or_else(|| slug.to_string(), |f| f(slug))
}

/// Ported for parity with upstream; the HTTP API reports annotations instead, so only tests use it.
#[cfg(test)]
pub fn catalog_server_model(catalog: &ProviderCatalog, entry: &ProviderCatalogModel) -> ServerModel {
    ServerModel {
        slug: entry.slug.clone(),
        name: entry.name.clone(),
        aliases: entry.aliases.clone(),
        is_custom: false,
        is_default: catalog.default_chat_model.as_deref() == Some(entry.slug.as_str()),
        is_legacy: entry.status == ModelStatus::Legacy,
        badge_new: entry.badge_new,
    }
}

/// Marks models legacy when the catalog says so, and clears a stale legacy mark otherwise.
pub fn classify_catalog_models(
    models: &[ServerModel],
    catalog: Option<&ProviderCatalog>,
    matching: Option<FamilyFn>,
) -> Vec<ServerModel> {
    models
        .iter()
        .map(|model| {
            if model.is_custom {
                return model.clone();
            }
            let entry = catalog.and_then(|c| {
                c.models
                    .iter()
                    .find(|candidate| candidate.slug == model.slug)
                    .or_else(|| {
                        let family = family_of(matching, &model.slug);
                        c.models.iter().find(|candidate| candidate.slug == family)
                    })
            });
            let mut next = model.clone();
            next.is_legacy = entry.is_some_and(|e| e.status == ModelStatus::Legacy);
            if let Some(entry) = entry {
                next.badge_new = entry.badge_new;
            }
            next
        })
        .collect()
}

/// Moves the default flag (and the previous default's aliases) onto the catalog's default model.
pub fn apply_catalog_default(
    models: &[ServerModel],
    catalog: Option<&ProviderCatalog>,
    matching: Option<FamilyFn>,
) -> Vec<ServerModel> {
    let Some(requested) = catalog.and_then(|c| c.default_chat_model.as_deref()) else {
        return models.to_vec();
    };
    let slug = models
        .iter()
        .find(|m| m.slug == requested)
        .map(|m| m.slug.clone())
        .or_else(|| {
            matching?;
            let wanted = family_of(matching, requested);
            models
                .iter()
                .find(|m| !m.is_custom && family_of(matching, &m.slug) == wanted)
                .map(|m| m.slug.clone())
        });
    let Some(slug) = slug else {
        return models.to_vec();
    };
    let Some(previous) = models.iter().find(|m| m.is_default && m.slug != slug) else {
        return models.to_vec();
    };
    let moved_aliases = previous.aliases.clone().unwrap_or_default();
    models
        .iter()
        .map(|model| {
            let mut next = model.clone();
            if model.slug == previous.slug {
                next.is_default = false;
                next.aliases = None;
            } else if model.slug == slug {
                next.is_default = true;
                let mut aliases = model.aliases.clone().unwrap_or_default();
                for alias in &moved_aliases {
                    if !aliases.contains(alias) {
                        aliases.push(alias.clone());
                    }
                }
                next.aliases = (!aliases.is_empty()).then_some(aliases);
            }
            next
        })
        .collect()
}

pub fn apply_model_catalog(
    models: &[ServerModel],
    catalog: Option<&ProviderCatalog>,
    matching: Option<FamilyFn>,
) -> Vec<ServerModel> {
    apply_catalog_default(&classify_catalog_models(models, catalog, matching), catalog, matching)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(slug: &str, status: ModelStatus) -> ProviderCatalogModel {
        ProviderCatalogModel {
            slug: slug.to_string(),
            name: slug.to_string(),
            short_name: None,
            sub_provider: None,
            aliases: None,
            status,
            badge_new: false,
            capabilities: None,
            adapter: None,
            profile_adapter: None,
        }
    }

    fn model(slug: &str) -> ServerModel {
        ServerModel {
            slug: slug.to_string(),
            name: slug.to_string(),
            ..Default::default()
        }
    }

    fn catalog(default: Option<&str>) -> ProviderCatalog {
        ProviderCatalog {
            models: vec![
                entry("gpt-6", ModelStatus::Current),
                entry("gpt-5", ModelStatus::Legacy),
            ],
            default_chat_model: default.map(str::to_string),
        }
    }

    #[test]
    fn classifies_legacy_by_slug_or_family_and_clears_stale_marks() {
        let mut stale = model("gpt-6");
        stale.is_legacy = true;
        let mut custom = model("gpt-5");
        custom.is_custom = true;
        let result = classify_catalog_models(
            &[model("gpt-5"), stale, model("openai.gpt-5"), custom, model("unlisted")],
            Some(&catalog(None)),
            Some(codex_model_family),
        );
        let legacy: Vec<bool> = result.iter().map(|m| m.is_legacy).collect();
        assert_eq!(legacy, vec![true, false, true, false, false]);
    }

    #[test]
    fn without_a_catalog_models_are_unchanged_apart_from_clearing_legacy() {
        let mut m = model("x");
        m.is_legacy = true;
        assert!(!classify_catalog_models(&[m], None, None)[0].is_legacy);
    }

    #[test]
    fn moves_the_default_and_its_aliases_to_the_catalog_default() {
        let mut old = model("gpt-5");
        old.is_default = true;
        old.aliases = Some(vec!["latest".to_string()]);
        let result = apply_catalog_default(&[old, model("gpt-6")], Some(&catalog(Some("gpt-6"))), None);
        assert!(!result[0].is_default && result[0].aliases.is_none());
        assert!(result[1].is_default);
        assert_eq!(result[1].aliases, Some(vec!["latest".to_string()]));
    }

    #[test]
    fn leaves_models_alone_when_the_default_is_absent_or_already_set() {
        let mut current = model("gpt-6");
        current.is_default = true;
        let models = vec![current, model("gpt-5")];
        assert_eq!(
            apply_catalog_default(&models, Some(&catalog(Some("gpt-6"))), None),
            models
        );
        assert_eq!(
            apply_catalog_default(&models, Some(&catalog(Some("missing"))), None),
            models
        );
        assert_eq!(apply_catalog_default(&models, None, None), models);
    }

    #[test]
    fn default_matching_uses_the_family_for_prefixed_slugs() {
        let mut old = model("gpt-5");
        old.is_default = true;
        let result = apply_catalog_default(
            &[old, model("openai.gpt-6")],
            Some(&catalog(Some("gpt-6"))),
            Some(codex_model_family),
        );
        assert!(result[1].is_default);
    }

    #[test]
    fn codex_family_strips_only_the_openai_gpt_prefix() {
        assert_eq!(codex_model_family("openai.gpt-6"), "gpt-6");
        assert_eq!(codex_model_family("openai.other"), "openai.other");
        assert_eq!(codex_model_family("gpt-6"), "gpt-6");
    }

    #[test]
    fn catalog_server_model_flags_default_and_legacy() {
        let c = catalog(Some("gpt-6"));
        assert!(catalog_server_model(&c, &c.models[0]).is_default);
        assert!(catalog_server_model(&c, &c.models[1]).is_legacy);
    }
}
