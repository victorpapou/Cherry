//! The words of the interface, one place for every platform (owner
//! 2026-12-18): the Fluent files under `locales/` are the single source —
//! the Swift facade asks by key, and a future Windows UI would read the
//! same files. No UI here, only words.

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};

use fluent::concurrent::FluentBundle;
use fluent::{FluentArgs, FluentResource};
use unic_langid::LanguageIdentifier;

const EN: &str = include_str!("../locales/en.ftl");
const RU: &str = include_str!("../locales/ru.ftl");

/// Locale → bundle, built once and kept. The concurrent bundle is `Send`,
/// so the map can sit behind a plain `Mutex`.
fn bundles() -> &'static Mutex<HashMap<String, FluentBundle<FluentResource>>> {
    static BUNDLES: OnceLock<Mutex<HashMap<String, FluentBundle<FluentResource>>>> =
        OnceLock::new();
    BUNDLES.get_or_init(|| Mutex::new(HashMap::new()))
}

fn bundle(locale: &str) -> FluentBundle<FluentResource> {
    // The locale's own file; anything unknown lands on the English floor.
    let (source, lang) = match locale {
        "ru" => (RU, "ru"),
        _ => (EN, "en"),
    };
    let resource = FluentResource::try_new(source.to_owned()).expect("a valid .ftl file");
    let langid: LanguageIdentifier = lang.parse().expect("a valid language id");
    let mut bundle = FluentBundle::new_concurrent(vec![langid]);
    bundle
        .add_resource(resource)
        .expect("no duplicate message ids");
    bundle
}

/// The word by its key: the locale's file, English as the floor, the key
/// itself when neither knows it — a typo must not blank the interface.
pub fn text(key: &str, locale: &str) -> String {
    text_with(key, locale, &[])
}

/// The same with `{ $name }` placeholders filled from `args` — a word that
/// carries a number, a name or an error.
pub fn text_with(key: &str, locale: &str, args: &[(&str, &str)]) -> String {
    let mut fluent = FluentArgs::new();
    for (name, value) in args {
        fluent.set(name.to_owned(), value.to_owned());
    }
    let mut bundles = bundles().lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let bundle = bundles
        .entry(locale.to_owned())
        .or_insert_with(|| bundle(locale));
    let Some(message) = bundle.get_message(key) else {
        return key.to_owned();
    };
    let Some(pattern) = message.value() else {
        return key.to_owned();
    };
    let mut errors = Vec::new();
    bundle.format_pattern(pattern, Some(&fluent), &mut errors).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words_come_from_the_locale_files() {
        assert_eq!(
            text("crash-toast-message", "en"),
            "Crashed? Tap to tell us!"
        );
        assert_eq!(
            text("crash-toast-message", "ru"),
            "Приложение крашнулось? Нажми и расскажи нам!"
        );
    }

    #[test]
    fn an_unknown_locale_lands_on_the_english_floor() {
        assert_eq!(
            text("crash-toast-close-tip", "de"),
            "Dismiss"
        );
    }

    #[test]
    fn an_unknown_key_returns_itself() {
        assert_eq!(text("no-such-word", "ru"), "no-such-word");
    }
}
