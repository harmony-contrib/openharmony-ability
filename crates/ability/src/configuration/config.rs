use napi_derive_ohos::napi;
use napi_ohos::{bindgen_prelude::Object, Result};

use super::{ColorMode, Direction, ScreenDensity};

#[derive(Clone, Debug, PartialEq)]
pub struct Configuration {
    pub language: String,
    pub color_mode: ColorMode,
    pub direction: Direction,
    pub screen_density: ScreenDensity,
    pub display_id: i32,
    pub has_pointer_device: bool,
    pub font_size_scale: f64,
    pub font_weight_scale: f64,
    pub mcc: String,
    pub mnc: String,
}

impl Default for Configuration {
    fn default() -> Self {
        Configuration {
            language: String::new(),
            color_mode: ColorMode::NoSet,
            direction: Direction::NoSet,
            screen_density: ScreenDensity::NoSet,
            display_id: 0,
            has_pointer_device: false,
            font_size_scale: 1.0,
            font_weight_scale: 1.0,
            mcc: String::new(),
            mnc: String::new(),
        }
    }
}

/// Optional N-API representation of OpenHarmony's `@ohos.app.ability.Configuration`.
///
/// Every property on the ArkTS `Configuration` interface is optional, and
/// `UIAbility.onConfigurationUpdate` may deliver partial delta objects or omit fields
/// such as `mcc`/`mnc` on Wi-Fi-only devices. Parsing into optional fields allows both
/// `AbilityInitContext` startup seeding and `onConfigurationUpdated` runtime updates to
/// merge cleanly onto an existing [`Configuration`] without failing N-API conversion.
#[napi(object)]
#[derive(Clone, Debug, Default, PartialEq)]
pub struct AbilityInitConfiguration {
    pub language: Option<String>,
    pub color_mode: Option<i32>,
    pub direction: Option<i32>,
    pub screen_density: Option<i32>,
    pub display_id: Option<i32>,
    pub has_pointer_device: Option<bool>,
    pub font_size_scale: Option<f64>,
    pub font_weight_scale: Option<f64>,
    pub mcc: Option<String>,
    pub mnc: Option<String>,
}

impl AbilityInitConfiguration {
    pub fn from_object(configuration: &Object<'_>) -> Result<Self> {
        Ok(Self {
            language: configuration.get("language")?,
            color_mode: configuration.get("colorMode")?,
            direction: configuration.get("direction")?,
            screen_density: configuration.get("screenDensity")?,
            display_id: configuration.get("displayId")?,
            has_pointer_device: configuration.get("hasPointerDevice")?,
            font_size_scale: configuration.get("fontSizeScale")?,
            font_weight_scale: configuration.get("fontWeightScale")?,
            mcc: configuration.get("mcc")?,
            mnc: configuration.get("mnc")?,
        })
    }

    /// Fills unset / empty / `NoSet` fields from a device-level `ResourceManager`
    /// snapshot during cold-start seeding.
    ///
    /// Populated `context.config` fields (such as an app-level `setColorMode`
    /// override or BCP-47 `language`) are always preserved.
    pub fn apply_device_configuration(
        &mut self,
        device: &ohos_resource_manager_binding::Configuration,
    ) {
        if self.language.as_deref().unwrap_or("").is_empty() {
            if let Some(locale) = &device.locale {
                if !locale.is_empty() {
                    self.language = Some(locale.replace('_', "-"));
                }
            }
        }
        if self
            .color_mode
            .map(ColorMode::from)
            .unwrap_or(ColorMode::NoSet)
            == ColorMode::NoSet
        {
            self.color_mode = match device.color_mode {
                ohos_resource_manager_binding::ColorMode::Dark => Some(0),
                ohos_resource_manager_binding::ColorMode::Light => Some(1),
                _ => self.color_mode,
            };
        }
        if self
            .direction
            .map(Direction::from)
            .unwrap_or(Direction::NoSet)
            == Direction::NoSet
        {
            self.direction = match device.direction {
                ohos_resource_manager_binding::Direction::Vertical => Some(0),
                ohos_resource_manager_binding::Direction::Horizontal => Some(1),
                _ => self.direction,
            };
        }
        if self
            .screen_density
            .map(ScreenDensity::from)
            .unwrap_or(ScreenDensity::NoSet)
            == ScreenDensity::NoSet
        {
            if let Some(density) = device.screen_density {
                let density_value = match density {
                    ohos_resource_manager_binding::ScreenDensity::ScreenSDPI => Some(120),
                    ohos_resource_manager_binding::ScreenDensity::ScreenMDPI => Some(160),
                    ohos_resource_manager_binding::ScreenDensity::ScreenLDPI => Some(240),
                    ohos_resource_manager_binding::ScreenDensity::ScreenXLDPI => Some(320),
                    ohos_resource_manager_binding::ScreenDensity::ScreenXXLDPI => Some(480),
                    ohos_resource_manager_binding::ScreenDensity::ScreenXXXLDPI => Some(640),
                    _ => None,
                };
                if let Some(value) = density_value {
                    self.screen_density = Some(value);
                }
            }
        }
        if self.mcc.as_deref().unwrap_or("").is_empty() && device.mcc != 0 {
            self.mcc = Some(device.mcc.to_string());
        }
        if self.mnc.as_deref().unwrap_or("").is_empty() && device.mnc != 0 {
            self.mnc = Some(device.mnc.to_string());
        }
    }

    pub fn apply_to(&self, base: &Configuration) -> Configuration {
        Configuration {
            language: self
                .language
                .clone()
                .unwrap_or_else(|| base.language.clone()),
            color_mode: self
                .color_mode
                .map(ColorMode::from)
                .unwrap_or(base.color_mode),
            direction: self
                .direction
                .map(Direction::from)
                .unwrap_or(base.direction),
            screen_density: self
                .screen_density
                .map(ScreenDensity::from)
                .unwrap_or(base.screen_density),
            display_id: self.display_id.unwrap_or(base.display_id),
            has_pointer_device: self.has_pointer_device.unwrap_or(base.has_pointer_device),
            font_size_scale: self.font_size_scale.unwrap_or(base.font_size_scale),
            font_weight_scale: self.font_weight_scale.unwrap_or(base.font_weight_scale),
            mcc: self.mcc.clone().unwrap_or_else(|| base.mcc.clone()),
            mnc: self.mnc.clone().unwrap_or_else(|| base.mnc.clone()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_update_preserves_base_configuration() {
        let base = Configuration {
            language: "zh-Hans".to_string(),
            color_mode: ColorMode::Light,
            direction: Direction::Horizontal,
            screen_density: ScreenDensity::XXLDPI,
            display_id: 2,
            has_pointer_device: true,
            font_size_scale: 1.25,
            font_weight_scale: 1.1,
            mcc: "460".to_string(),
            mnc: "01".to_string(),
        };

        let merged = AbilityInitConfiguration::default().apply_to(&base);
        assert_eq!(merged, base);
    }

    #[test]
    fn partial_update_overrides_only_present_fields() {
        let base = Configuration {
            language: "en-US".to_string(),
            color_mode: ColorMode::Light,
            direction: Direction::Horizontal,
            screen_density: ScreenDensity::XLDPI,
            display_id: 0,
            has_pointer_device: true,
            font_size_scale: 1.0,
            font_weight_scale: 1.0,
            mcc: String::new(),
            mnc: String::new(),
        };

        let delta = AbilityInitConfiguration {
            color_mode: Some(0),
            font_size_scale: Some(1.15),
            ..Default::default()
        };

        let merged = delta.apply_to(&base);
        assert_eq!(merged.color_mode, ColorMode::Dark);
        assert_eq!(merged.font_size_scale, 1.15);
        assert_eq!(merged.language, "en-US");
        assert_eq!(merged.direction, Direction::Horizontal);
        assert_eq!(merged.screen_density, ScreenDensity::XLDPI);
        assert!(merged.has_pointer_device);
    }

    #[test]
    fn apply_device_configuration_preserves_populated_fields_and_fills_unset() {
        use ohos_resource_manager_binding::{
            ColorMode as DeviceColorMode, DeviceType, Direction as DeviceDirection,
            ScreenDensity as DeviceScreenDensity,
        };

        let device = ohos_resource_manager_binding::Configuration {
            direction: DeviceDirection::Vertical,
            locale: Some("zh_Hans_CN".to_string()),
            device_type: DeviceType::Phone,
            screen_density: Some(DeviceScreenDensity::ScreenSDPI),
            raw_screen_density: 1,
            color_mode: DeviceColorMode::Dark,
            mcc: 460,
            mnc: 11,
        };

        // Populated app-level context.config fields must NOT be overwritten.
        let mut populated = AbilityInitConfiguration {
            language: Some("en-US".to_string()),
            color_mode: Some(1),
            direction: Some(1),
            screen_density: Some(160),
            mcc: Some("310".to_string()),
            mnc: Some("01".to_string()),
            ..Default::default()
        };
        populated.apply_device_configuration(&device);
        assert_eq!(populated.language.as_deref(), Some("en-US"));
        assert_eq!(populated.color_mode, Some(1));
        assert_eq!(populated.direction, Some(1));
        assert_eq!(populated.screen_density, Some(160));
        assert_eq!(populated.mcc.as_deref(), Some("310"));
        assert_eq!(populated.mnc.as_deref(), Some("01"));

        // Unset / empty / NoSet fields are backfilled from ResourceManager.
        let mut unset = AbilityInitConfiguration {
            language: Some(String::new()),
            color_mode: Some(-1),
            direction: Some(-1),
            screen_density: Some(0),
            mcc: None,
            mnc: Some(String::new()),
            ..Default::default()
        };
        unset.apply_device_configuration(&device);
        assert_eq!(unset.language.as_deref(), Some("zh-Hans-CN"));
        assert_eq!(unset.color_mode, Some(0));
        assert_eq!(unset.direction, Some(0));
        assert_eq!(unset.screen_density, Some(120));
        assert_eq!(unset.mcc.as_deref(), Some("460"));
        assert_eq!(unset.mnc.as_deref(), Some("11"));
    }
}
