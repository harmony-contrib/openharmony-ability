/// OpenHarmony `@ohos.app.ability.AbilityConstant.MemoryLevel` values.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(i32)]
pub enum MemoryLevel {
    /// Moderate memory pressure (`MEMORY_LEVEL_MODERATE = 0`).
    Moderate = 0,
    /// Low memory pressure (`MEMORY_LEVEL_LOW = 1`).
    Low = 1,
    /// Critical memory pressure (`MEMORY_LEVEL_CRITICAL = 2`).
    Critical = 2,
    /// UI hidden (`MEMORY_LEVEL_UI_HIDDEN = 3`, API 24+).
    UiHidden = 3,
    /// Background moderate memory pressure (`MEMORY_LEVEL_BACKGROUND_MODERATE = 4`, API 24+).
    BackgroundModerate = 4,
    /// Background low memory pressure (`MEMORY_LEVEL_BACKGROUND_LOW = 5`, API 24+).
    BackgroundLow = 5,
    /// Background critical memory pressure (`MEMORY_LEVEL_BACKGROUND_CRITICAL = 6`, API 24+).
    BackgroundCritical = 6,
}

impl MemoryLevel {
    /// Returns whether this memory level represents low or critical memory pressure
    /// (`Low`, `Critical`, `BackgroundLow`, or `BackgroundCritical`).
    pub const fn is_low_or_critical(&self) -> bool {
        matches!(
            self,
            Self::Low | Self::Critical | Self::BackgroundLow | Self::BackgroundCritical
        )
    }
}

impl From<i32> for MemoryLevel {
    fn from(value: i32) -> Self {
        match value {
            0 => Self::Moderate,
            1 => Self::Low,
            2 => Self::Critical,
            3 => Self::UiHidden,
            4 => Self::BackgroundModerate,
            5 => Self::BackgroundLow,
            6 => Self::BackgroundCritical,
            _ => Self::Moderate,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::MemoryLevel;

    #[test]
    fn memory_level_matches_ohos_constants() {
        assert_eq!(MemoryLevel::Moderate as i32, 0);
        assert_eq!(MemoryLevel::Low as i32, 1);
        assert_eq!(MemoryLevel::Critical as i32, 2);
        assert_eq!(MemoryLevel::UiHidden as i32, 3);
        assert_eq!(MemoryLevel::BackgroundModerate as i32, 4);
        assert_eq!(MemoryLevel::BackgroundLow as i32, 5);
        assert_eq!(MemoryLevel::BackgroundCritical as i32, 6);

        assert_eq!(MemoryLevel::from(0), MemoryLevel::Moderate);
        assert_eq!(MemoryLevel::from(1), MemoryLevel::Low);
        assert_eq!(MemoryLevel::from(2), MemoryLevel::Critical);
        assert_eq!(MemoryLevel::from(3), MemoryLevel::UiHidden);
        assert_eq!(MemoryLevel::from(4), MemoryLevel::BackgroundModerate);
        assert_eq!(MemoryLevel::from(5), MemoryLevel::BackgroundLow);
        assert_eq!(MemoryLevel::from(6), MemoryLevel::BackgroundCritical);
        assert_eq!(MemoryLevel::from(-1), MemoryLevel::Moderate);
        assert_eq!(MemoryLevel::from(99), MemoryLevel::Moderate);

        assert!(!MemoryLevel::Moderate.is_low_or_critical());
        assert!(MemoryLevel::Low.is_low_or_critical());
        assert!(MemoryLevel::Critical.is_low_or_critical());
        assert!(!MemoryLevel::UiHidden.is_low_or_critical());
        assert!(!MemoryLevel::BackgroundModerate.is_low_or_critical());
        assert!(MemoryLevel::BackgroundLow.is_low_or_critical());
        assert!(MemoryLevel::BackgroundCritical.is_low_or_critical());
    }
}
