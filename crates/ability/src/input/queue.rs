#[cfg(feature = "keyboard")]
use std::sync::{
    atomic::{AtomicU8, Ordering},
    Weak,
};
use std::{
    collections::{HashMap, VecDeque},
    sync::{Arc, Mutex},
};

#[derive(Clone)]
pub(crate) struct InputOwner {
    name: String,
    lifetime: Arc<()>,
}

enum InputKind {
    Ordinary,
    #[cfg(feature = "keyboard")]
    Key(Arc<AtomicU8>),
}

pub(crate) enum Delivery<T> {
    Input {
        owner: String,
        value: T,
        ime_consumed: Option<bool>,
    },
    Wake,
}

#[derive(Clone, Copy)]
struct ActiveTouchContact {
    seq: u64,
    arkui_device_id: Option<i32>,
}

enum Entry<T> {
    Input {
        owner: InputOwner,
        value: T,
        kind: InputKind,
        enriched: bool,
        seq: u64,
    },
    Wake,
}

pub(crate) trait QueuedInput {
    fn unenriched_terminal_touch(&self) -> Option<(i64, i32)> {
        None
    }
}

impl QueuedInput for crate::InputEvent {
    fn unenriched_terminal_touch(&self) -> Option<(i64, i32)> {
        match self {
            crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(touch))
                if matches!(
                    touch.event_type,
                    ohos_xcomponent_binding::TouchEvent::Up
                        | ohos_xcomponent_binding::TouchEvent::Cancel
                ) =>
            {
                Some((touch.device_id, touch.id))
            }
            _ => None,
        }
    }
}

struct State<T> {
    owners: HashMap<String, Arc<()>>,
    events: VecDeque<Entry<T>>,
    #[cfg(feature = "keyboard")]
    current_keys: HashMap<String, Weak<AtomicU8>>,
    active_touch_contacts: HashMap<String, HashMap<(i64, i32), ActiveTouchContact>>,
    next_seq: u64,
}

pub(crate) struct InputQueue<T> {
    state: Mutex<State<T>>,
}

impl<T> Default for InputQueue<T> {
    fn default() -> Self {
        Self {
            state: Mutex::new(State {
                owners: HashMap::new(),
                events: VecDeque::new(),
                #[cfg(feature = "keyboard")]
                current_keys: HashMap::new(),
                active_touch_contacts: HashMap::new(),
                next_seq: 0,
            }),
        }
    }
}

impl<T> InputQueue<T> {
    pub(crate) fn activate(&self, name: &str) -> Result<InputOwner, &'static str> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| "Native input queue poisoned")?;
        let lifetime = Arc::new(());
        state.owners.insert(name.to_owned(), lifetime.clone());
        #[cfg(feature = "keyboard")]
        state.current_keys.remove(name);
        state.active_touch_contacts.remove(name);
        state
            .events
            .retain(|entry| !matches!(entry, Entry::Input { owner, .. } if owner.name == name));
        Ok(InputOwner {
            name: name.to_owned(),
            lifetime,
        })
    }

    pub(crate) fn discard(&self, name: &str) -> Result<(), &'static str> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| "Native input queue poisoned")?;
        state.owners.remove(name);
        #[cfg(feature = "keyboard")]
        state.current_keys.remove(name);
        state.active_touch_contacts.remove(name);
        state
            .events
            .retain(|entry| !matches!(entry, Entry::Input { owner, .. } if owner.name == name));
        Ok(())
    }

    pub(crate) fn push(&self, owner: &InputOwner, value: T) -> Result<bool, &'static str> {
        self.push_with_kind(owner, value, InputKind::Ordinary)
    }

    #[cfg(feature = "keyboard")]
    pub(crate) fn push_key(&self, owner: &InputOwner, value: T) -> Result<bool, &'static str> {
        self.push_with_kind(owner, value, InputKind::Key(Arc::new(AtomicU8::new(0))))
    }

    fn push_with_kind(
        &self,
        owner: &InputOwner,
        value: T,
        kind: InputKind,
    ) -> Result<bool, &'static str> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| "Native input queue poisoned")?;
        if !state
            .owners
            .get(&owner.name)
            .is_some_and(|active| Arc::ptr_eq(active, &owner.lifetime))
        {
            return Ok(false);
        }
        #[cfg(feature = "keyboard")]
        if let InputKind::Key(disposition) = &kind {
            if let Some(previous) = state
                .current_keys
                .insert(owner.name.clone(), Arc::downgrade(disposition))
                .and_then(|previous| previous.upgrade())
            {
                let _ = previous.compare_exchange(0, 2, Ordering::AcqRel, Ordering::Acquire);
            }
        }
        state.next_seq = state.next_seq.wrapping_add(1);
        let seq = state.next_seq;
        state.events.push_back(Entry::Input {
            owner: owner.clone(),
            value,
            kind,
            enriched: false,
            seq,
        });
        Ok(true)
    }

    #[cfg(feature = "keyboard")]
    pub(crate) fn after_ime(&self, owner: &InputOwner) -> Result<(), &'static str> {
        self.resolve_key(owner, 1)
    }

    #[cfg(feature = "keyboard")]
    pub(crate) fn ime_edit(&self, owner: &InputOwner) -> Result<(), &'static str> {
        self.resolve_key(owner, 2)
    }

    #[cfg(feature = "keyboard")]
    fn resolve_key(&self, owner: &InputOwner, resolved: u8) -> Result<(), &'static str> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| "Native input queue poisoned")?;
        // Pre/post callbacks belong to the current platform dispatch, not a timestamp.
        // Repeated physical transitions with identical timestamps remain distinct entries.
        if state
            .owners
            .get(&owner.name)
            .is_some_and(|active| Arc::ptr_eq(active, &owner.lifetime))
        {
            if let Some(disposition) = state
                .current_keys
                .remove(&owner.name)
                .and_then(|current| current.upgrade())
            {
                let _ =
                    disposition.compare_exchange(0, resolved, Ordering::AcqRel, Ordering::Acquire);
            }
        }
        Ok(())
    }

    pub(crate) fn wake(&self) -> Result<(), &'static str> {
        self.state
            .lock()
            .map_err(|_| "Native input queue poisoned")?
            .events
            .push_back(Entry::Wake);
        Ok(())
    }

    pub(crate) fn has_pending(&self) -> bool {
        self.state
            .lock()
            .map(|state| !state.events.is_empty())
            .unwrap_or(false)
    }

    pub(crate) fn pop(&self) -> Result<Option<Delivery<T>>, &'static str>
    where
        T: QueuedInput,
    {
        let mut state = self
            .state
            .lock()
            .map_err(|_| "Native input queue poisoned")?;
        // IME post callbacks may arrive after a foreground wake. An unresolved
        // key is not evidence of consumption, and must not stall unrelated wakes.
        let ready = state.events.iter().position(|entry| match entry {
            #[cfg(feature = "keyboard")]
            Entry::Input {
                kind: InputKind::Key(disposition),
                ..
            } => disposition.load(Ordering::Acquire) != 0,
            _ => true,
        });
        Ok(ready
            .and_then(|index| state.events.remove(index))
            .map(|entry| match entry {
                Entry::Wake => Delivery::Wake,
                Entry::Input {
                    owner,
                    value,
                    kind,
                    enriched,
                    seq,
                } => {
                    if !enriched {
                        if let Some(contact) = value.unenriched_terminal_touch() {
                            if let Some(contacts) = state.active_touch_contacts.get_mut(&owner.name)
                            {
                                if contacts
                                    .get(&contact)
                                    .is_some_and(|active| active.seq < seq)
                                {
                                    contacts.remove(&contact);
                                    if contacts.is_empty() {
                                        state.active_touch_contacts.remove(&owner.name);
                                    }
                                }
                            }
                        }
                    }
                    Delivery::Input {
                        owner: owner.name,
                        value,
                        ime_consumed: match kind {
                            InputKind::Ordinary => None,
                            #[cfg(feature = "keyboard")]
                            InputKind::Key(disposition) => {
                                Some(disposition.load(Ordering::Acquire) != 1)
                            }
                        },
                    }
                }
            }))
    }
}

impl InputQueue<crate::InputEvent> {
    pub(crate) fn enrich_mouse(
        &self,
        owner: &InputOwner,
        timestamp: i64,
        apply: impl FnOnce(&mut crate::MouseInputData),
    ) -> Result<bool, &'static str> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| "Native input queue poisoned")?;
        if !state
            .owners
            .get(&owner.name)
            .is_some_and(|active| Arc::ptr_eq(active, &owner.lifetime))
        {
            return Ok(false);
        }
        let Some(entry) = state.events.iter_mut().rev().find(|entry| {
            matches!(
                entry,
                Entry::Input {
                    owner: entry_owner,
                    value: crate::InputEvent::XComponent(crate::XComponentInputEvent::Mouse(mouse)),
                    enriched: false,
                    ..
                } if entry_owner.name == owner.name
                    && Arc::ptr_eq(&entry_owner.lifetime, &owner.lifetime)
                    && mouse.timestamp == timestamp
            )
        }) else {
            return Ok(false);
        };
        if let Entry::Input {
            value: crate::InputEvent::XComponent(crate::XComponentInputEvent::Mouse(mouse)),
            enriched,
            ..
        } = entry
        {
            apply(mouse);
            *enriched = true;
        }
        Ok(true)
    }

    pub(crate) fn reconcile_touch(
        &self,
        owner: &InputOwner,
        timestamp: i64,
        meta: crate::input::ArkUiTouchMeta,
        apply: impl FnOnce(&mut crate::TouchInputData),
    ) -> Result<bool, &'static str> {
        use ohos_xcomponent_binding::{EventSource, TouchEvent};

        let mut state = self
            .state
            .lock()
            .map_err(|_| "Native input queue poisoned")?;
        if !state
            .owners
            .get(&owner.name)
            .is_some_and(|active| Arc::ptr_eq(active, &owner.lifetime))
        {
            return Ok(false);
        }
        let Some(index) = state.events.iter().rposition(|entry| {
            matches!(
                entry,
                Entry::Input {
                    owner: entry_owner,
                    value: crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(touch)),
                    enriched: false,
                    ..
                } if entry_owner.name == owner.name
                    && Arc::ptr_eq(&entry_owner.lifetime, &owner.lifetime)
                    && touch.timestamp == timestamp
            )
        }) else {
            return Ok(false);
        };
        let (touch_source, touch_device_id, touch_id, touch_event_type, entry_seq) =
            match &state.events[index] {
                Entry::Input {
                    value: crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(touch)),
                    seq,
                    ..
                } => (
                    touch.source,
                    touch.device_id,
                    touch.id,
                    touch.event_type,
                    *seq,
                ),
                _ => return Ok(false),
            };
        let contact_key = (touch_device_id, touch_id);
        let matches_active_contact = |active: &ActiveTouchContact| {
            active.seq < entry_seq
                && !matches!(
                    (active.arkui_device_id, meta.device_id),
                    (Some(a), Some(b)) if a != b
                )
        };
        let is_mouse = if !meta.is_mouse() {
            false
        } else if meta.is_degraded_mouse_source_unknown_tool() {
            let is_known_touchpad = touch_source == EventSource::Touchpad;
            let is_active_terminal_release =
                matches!(touch_event_type, TouchEvent::Up | TouchEvent::Cancel)
                    && state
                        .active_touch_contacts
                        .get(&owner.name)
                        .and_then(|contacts| contacts.get(&contact_key))
                        .is_some_and(matches_active_contact);
            !(is_known_touchpad || is_active_terminal_release)
        } else {
            true
        };
        if is_mouse {
            state.events.remove(index);
        } else {
            let track_touchpad_contact = touch_source == EventSource::Touchpad
                || meta.source_type
                    == ohos_arkui_binding::arkui_input_binding::UIInputSourceType::Mouse;
            match touch_event_type {
                TouchEvent::Down | TouchEvent::Move if track_touchpad_contact => {
                    let contacts = state
                        .active_touch_contacts
                        .entry(owner.name.clone())
                        .or_default();
                    if contacts
                        .get(&contact_key)
                        .is_none_or(|active| active.seq <= entry_seq)
                    {
                        contacts.insert(
                            contact_key,
                            ActiveTouchContact {
                                seq: entry_seq,
                                arkui_device_id: meta.device_id,
                            },
                        );
                    }
                }
                TouchEvent::Up | TouchEvent::Cancel => {
                    if let Some(contacts) = state.active_touch_contacts.get_mut(&owner.name) {
                        if contacts
                            .get(&contact_key)
                            .is_some_and(matches_active_contact)
                        {
                            contacts.remove(&contact_key);
                            if contacts.is_empty() {
                                state.active_touch_contacts.remove(&owner.name);
                            }
                        }
                    }
                }
                _ => {}
            }
            if let Some(Entry::Input {
                value: crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(touch)),
                enriched,
                ..
            }) = state.events.get_mut(index)
            {
                apply(touch);
                *enriched = true;
            }
        }
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    impl QueuedInput for &str {}
    impl QueuedInput for (i32, &str) {}
    impl QueuedInput for i32 {}

    fn input<T>(delivery: Option<Delivery<T>>) -> (String, T, Option<bool>) {
        match delivery.expect("queued delivery") {
            Delivery::Input {
                owner,
                value,
                ime_consumed,
            } => (owner, value, ime_consumed),
            Delivery::Wake => panic!("expected input"),
        }
    }

    #[test]
    fn input_edits_and_wake_share_fifo_order() {
        let queue = InputQueue::default();
        let main = queue.activate("main").unwrap();
        let child = queue.activate("child").unwrap();
        queue.push(&main, "delete").unwrap();
        queue.wake().unwrap();
        queue.push(&child, "preview").unwrap();
        queue.push(&main, "insert").unwrap();
        assert_eq!(input(queue.pop().unwrap()), ("main".into(), "delete", None));
        assert!(matches!(queue.pop().unwrap(), Some(Delivery::Wake)));
        assert_eq!(
            input(queue.pop().unwrap()),
            ("child".into(), "preview", None)
        );
        assert_eq!(input(queue.pop().unwrap()), ("main".into(), "insert", None));
        assert!(queue.pop().unwrap().is_none());
    }

    #[cfg(feature = "keyboard")]
    #[test]
    fn each_physical_key_is_delivered_once_without_timestamp_deduplication() {
        let queue = InputQueue::default();
        let owner = queue.activate("main").unwrap();
        for _ in 0..3 {
            queue.push_key(&owner, (42, "a")).unwrap();
            queue.after_ime(&owner).unwrap();
        }
        queue.push_key(&owner, (42, "a")).unwrap();
        queue.ime_edit(&owner).unwrap();
        queue.push(&owner, (42, "composition")).unwrap();
        for _ in 0..3 {
            assert_eq!(input(queue.pop().unwrap()).2, Some(false));
        }
        assert_eq!(input(queue.pop().unwrap()).2, Some(true));
        assert_eq!(input(queue.pop().unwrap()).1, (42, "composition"));
        assert!(queue.pop().unwrap().is_none());
    }

    #[cfg(feature = "keyboard")]
    #[test]
    fn foreground_wake_does_not_consume_a_key_before_its_post_ime_callback(
    ) -> Result<(), &'static str> {
        let queue = InputQueue::default();
        let owner = queue.activate("main")?;
        queue.push_key(&owner, "ctrl-w")?;
        queue.wake()?;
        assert!(matches!(queue.pop()?, Some(Delivery::Wake)));
        assert!(queue.pop()?.is_none());
        queue.after_ime(&owner)?;
        assert_eq!(input(queue.pop()?), ("main".into(), "ctrl-w", Some(false)));
        assert!(queue.pop()?.is_none());
        Ok(())
    }

    #[cfg(feature = "keyboard")]
    #[test]
    fn ime_edit_resolves_a_key_after_an_early_foreground_drain() -> Result<(), &'static str> {
        let queue = InputQueue::default();
        let owner = queue.activate("main")?;
        queue.push_key(&owner, "a")?;
        assert!(queue.pop()?.is_none());
        queue.ime_edit(&owner)?;
        queue.push(&owner, "committed text")?;
        assert_eq!(input(queue.pop()?), ("main".into(), "a", Some(true)));
        assert_eq!(input(queue.pop()?).1, "committed text");
        assert!(queue.pop()?.is_none());
        Ok(())
    }

    #[cfg(feature = "keyboard")]
    #[test]
    fn consumed_key_without_an_edit_is_delivered_before_the_next_key() {
        let queue = InputQueue::default();
        let owner = queue.activate("main").unwrap();
        assert!(!queue.has_pending());
        queue.push_key(&owner, "candidate navigation").unwrap();
        assert!(queue.has_pending());
        assert!(queue.pop().unwrap().is_none());
        queue.push_key(&owner, "next key").unwrap();
        assert_eq!(input(queue.pop().unwrap()).1, "candidate navigation");
        queue.after_ime(&owner).unwrap();
        assert_eq!(input(queue.pop().unwrap()).2, Some(false));
        assert!(!queue.has_pending());
    }

    #[cfg(feature = "keyboard")]
    #[test]
    fn key_resolution_never_crosses_owner_boundaries() {
        let queue = InputQueue::default();
        let main = queue.activate("main").unwrap();
        let child = queue.activate("child").unwrap();
        queue.push_key(&main, "main").unwrap();
        queue.push_key(&child, "child").unwrap();
        queue.after_ime(&main).unwrap();
        assert_eq!(input(queue.pop().unwrap()).2, Some(false));
        assert!(queue.pop().unwrap().is_none());
        queue.ime_edit(&child).unwrap();
        assert_eq!(input(queue.pop().unwrap()).2, Some(true));
    }

    #[cfg(feature = "keyboard")]
    #[test]
    fn duplicate_post_callback_cannot_reclassify_an_older_consumed_key() {
        let queue = InputQueue::default();
        let owner = queue.activate("main").unwrap();
        queue.push_key(&owner, "consumed").unwrap();
        queue.push_key(&owner, "unconsumed").unwrap();
        queue.after_ime(&owner).unwrap();
        queue.after_ime(&owner).unwrap();
        assert_eq!(input(queue.pop().unwrap()).2, Some(true));
        assert_eq!(input(queue.pop().unwrap()).2, Some(false));
        queue.after_ime(&owner).unwrap();
        assert!(queue.pop().unwrap().is_none());
    }

    #[cfg(feature = "keyboard")]
    #[test]
    fn retired_key_callbacks_cannot_change_replacement_disposition() {
        let queue = InputQueue::default();
        let old = queue.activate("main").unwrap();
        queue.push_key(&old, "old").unwrap();
        let replacement = queue.activate("main").unwrap();
        queue.push_key(&replacement, "replacement").unwrap();
        queue.after_ime(&old).unwrap();
        queue.ime_edit(&old).unwrap();
        queue.after_ime(&replacement).unwrap();
        assert_eq!(
            input(queue.pop().unwrap()),
            ("main".into(), "replacement", Some(false))
        );
        assert!(queue.pop().unwrap().is_none());
    }

    #[test]
    fn draining_releases_the_lock_before_the_handler_can_enqueue_or_retire() {
        let queue = InputQueue::default();
        let owner = queue.activate("main").unwrap();
        queue.push(&owner, 1).unwrap();
        assert_eq!(input(queue.pop().unwrap()).1, 1);
        queue.push(&owner, 2).unwrap();
        queue.discard("main").unwrap();
        queue.wake().unwrap();
        assert!(matches!(queue.pop().unwrap(), Some(Delivery::Wake)));
        assert!(queue.pop().unwrap().is_none());
    }

    #[test]
    fn retirement_and_replacement_reject_a_callback_already_running() {
        let queue = Arc::new(InputQueue::default());
        let old = queue.activate("main").unwrap();
        let child = queue.activate("child").unwrap();
        queue.push(&old, "stale pending edit").unwrap();
        queue.push(&child, "live child edit").unwrap();
        queue.wake().unwrap();
        let (resume, resumed) = std::sync::mpsc::channel();
        let callback = std::thread::spawn({
            let queue = queue.clone();
            move || {
                resumed.recv().unwrap();
                queue.push(&old, "late edit").unwrap()
            }
        });
        queue.discard("main").unwrap();
        let replacement = queue.activate("main").unwrap();
        resume.send(()).unwrap();
        assert!(!callback.join().unwrap());
        queue.push(&replacement, "replacement edit").unwrap();
        assert_eq!(input(queue.pop().unwrap()).1, "live child edit");
        assert!(matches!(queue.pop().unwrap(), Some(Delivery::Wake)));
        assert_eq!(input(queue.pop().unwrap()).1, "replacement edit");
        assert!(queue.pop().unwrap().is_none());
    }

    #[test]
    fn mouse_enrichment_matches_owner_once_and_rejects_retired_owners() {
        use ohos_xcomponent_binding::{MouseAction, MouseButton};

        let queue = InputQueue::<crate::InputEvent>::default();
        let main = queue.activate("main").unwrap();
        let child = queue.activate("child").unwrap();
        let base_mouse = crate::MouseInputData {
            x: 1.0,
            y: 2.0,
            window_x: None,
            window_y: None,
            screen_x: 1.0,
            screen_y: 2.0,
            timestamp: 77,
            action: MouseAction::Move,
            button: MouseButton::NoneButton,
            pointer_id: None,
            device_id: None,
            buttons_pressed: None,
            raw_delta_x: None,
            raw_delta_y: None,
        };
        queue
            .push(
                &main,
                crate::InputEvent::XComponent(crate::XComponentInputEvent::Mouse(base_mouse)),
            )
            .unwrap();
        // Wrong owner does not match.
        assert!(!queue
            .enrich_mouse(&child, 77, |mouse| mouse.device_id = Some(9))
            .unwrap());
        // Matching owner enriches once.
        assert!(queue
            .enrich_mouse(&main, 77, |mouse| {
                mouse.device_id = Some(5);
                mouse.raw_delta_x = Some(2.0);
            })
            .unwrap());
        // Second call does not re-enrich the same entry.
        assert!(!queue
            .enrich_mouse(&main, 77, |mouse| mouse.device_id = Some(99))
            .unwrap());

        let (_, event, _) = input(queue.pop().unwrap());
        let crate::InputEvent::XComponent(crate::XComponentInputEvent::Mouse(mouse)) = event else {
            panic!("expected mouse event");
        };
        assert_eq!(mouse.device_id, Some(5));
        assert_eq!(mouse.raw_delta_x, Some(2.0));

        // Retired owner cannot enrich replacement's queued event.
        let replacement = queue.activate("main").unwrap();
        queue
            .push(
                &replacement,
                crate::InputEvent::XComponent(crate::XComponentInputEvent::Mouse(base_mouse)),
            )
            .unwrap();
        assert!(!queue
            .enrich_mouse(&main, 77, |mouse| mouse.device_id = Some(123))
            .unwrap());
    }

    #[test]
    fn touch_reconciliation_purges_mouse_synthesized_touch_and_enriches_stylus() {
        use ohos_arkui_binding::arkui_input_binding::{
            UIInputEvent, UIInputSourceType, UIInputToolType,
        };
        use ohos_xcomponent_binding::{EventSource, TouchEvent, TouchPointData, TouchPointTool};

        let queue = InputQueue::<crate::InputEvent>::default();
        let owner = queue.activate("main").unwrap();
        let mouse_meta = crate::input::ArkUiTouchMeta {
            event_type: UIInputEvent::Mouse,
            source_type: UIInputSourceType::Mouse,
            tool_type: UIInputToolType::Mouse,
            device_id: None,
        };
        let pen_meta = crate::input::ArkUiTouchMeta {
            event_type: UIInputEvent::Touch,
            source_type: UIInputSourceType::TouchScreen,
            tool_type: UIInputToolType::Pen,
            device_id: Some(42),
        };

        let unknown_touch = crate::TouchInputData {
            source: EventSource::Unknown,
            id: 1,
            screen_x: 10.0,
            screen_y: 20.0,
            x: 10.0,
            y: 20.0,
            event_type: TouchEvent::Down,
            size: 1.0,
            force: 0.0,
            device_id: 0,
            timestamp: 100,
            touch_points: vec![TouchPointData {
                id: 1,
                event_tool_type: TouchPointTool::Unknown,
                ..Default::default()
            }],
            num_points: 1,
            stylus: None,
        };
        queue
            .push(
                &owner,
                crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(
                    unknown_touch.clone(),
                )),
            )
            .unwrap();
        assert!(queue
            .reconcile_touch(&owner, 100, mouse_meta, |_| {
                panic!("mouse touch must be removed")
            })
            .unwrap());
        assert!(queue.pop().unwrap().is_none());

        queue
            .push(
                &owner,
                crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(unknown_touch)),
            )
            .unwrap();
        assert!(queue
            .reconcile_touch(&owner, 100, pen_meta, |touch| {
                touch.device_id = 42;
                touch.stylus = Some(crate::StylusInputData {
                    pressure: 0.75,
                    tilt_x: 5.0,
                    tilt_y: -5.0,
                    rotation: Some(12.0),
                });
            })
            .unwrap());
        assert!(!queue
            .reconcile_touch(&owner, 100, mouse_meta, |_| {})
            .unwrap());

        let (_, event, _) = input(queue.pop().unwrap());
        let crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(touch)) = event else {
            panic!("expected touch event");
        };
        assert_eq!(touch.device_id, 42);
        assert!(touch.stylus.is_some());
    }

    #[test]
    fn touch_reconciliation_preserves_2in1_touchpad_and_pen_while_purging_mouse() {
        use ohos_arkui_binding::arkui_input_binding::{
            UIInputEvent, UIInputSourceType, UIInputToolType,
        };
        use ohos_xcomponent_binding::{EventSource, TouchEvent, TouchPointData, TouchPointTool};

        let queue = InputQueue::<crate::InputEvent>::default();
        let owner = queue.activate("main").unwrap();

        let make_touch = |source: EventSource, id: i32, event_type: TouchEvent, timestamp: i64| {
            crate::TouchInputData {
                source,
                id,
                screen_x: 10.0,
                screen_y: 20.0,
                x: 10.0,
                y: 20.0,
                event_type,
                size: 1.0,
                force: 0.5,
                device_id: 0,
                timestamp,
                touch_points: vec![TouchPointData {
                    id,
                    event_tool_type: TouchPointTool::Unknown,
                    ..Default::default()
                }],
                num_points: 1,
                stylus: None,
            }
        };

        // 2-in-1 touchpad and pen touches reported with Touch event_type must be preserved.
        let preserved_cases = [
            (
                EventSource::Touchpad,
                UIInputEvent::Touch,
                UIInputSourceType::Mouse,
                UIInputToolType::Touchpad,
                201,
                11,
            ),
            (
                EventSource::Touchpad,
                UIInputEvent::Touch,
                UIInputSourceType::Mouse,
                UIInputToolType::Finger,
                202,
                12,
            ),
            (
                EventSource::Touchscreen,
                UIInputEvent::Touch,
                UIInputSourceType::Mouse,
                UIInputToolType::Pen,
                203,
                13,
            ),
            (
                EventSource::Touchscreen,
                UIInputEvent::Touch,
                UIInputSourceType::TouchScreen,
                UIInputToolType::Pen,
                204,
                14,
            ),
        ];

        for (xc_source, event_type, source_type, tool_type, timestamp, enriched_device_id) in
            preserved_cases
        {
            queue
                .push(
                    &owner,
                    crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                        xc_source,
                        1,
                        TouchEvent::Down,
                        timestamp,
                    ))),
                )
                .unwrap();
            let meta = crate::input::ArkUiTouchMeta {
                event_type,
                source_type,
                tool_type,
                device_id: Some(enriched_device_id),
            };
            assert!(queue
                .reconcile_touch(&owner, timestamp, meta, |touch| {
                    let stylus =
                        (tool_type == UIInputToolType::Pen).then_some(crate::StylusInputData {
                            pressure: 0.5,
                            tilt_x: 0.0,
                            tilt_y: 0.0,
                            rotation: None,
                        });
                    touch.apply_touch_enrichment(Some(enriched_device_id), tool_type, stylus);
                })
                .unwrap());

            let (_, event, _) = input(queue.pop().unwrap());
            let crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(touch)) = event
            else {
                panic!("expected preserved touch event");
            };
            assert_eq!(touch.device_id, i64::from(enriched_device_id));
            assert_eq!(touch.stylus.is_some(), tool_type == UIInputToolType::Pen);
        }

        // Physical mouse touches and UIInputEvent::Mouse clickpad-synthesized touches must be purged.
        let purged_cases = [
            (
                EventSource::Unknown,
                UIInputEvent::Touch,
                UIInputSourceType::Mouse,
                UIInputToolType::Mouse,
                301,
            ),
            (
                EventSource::Unknown,
                UIInputEvent::Touch,
                UIInputSourceType::Mouse,
                UIInputToolType::Unknown,
                302,
            ),
            (
                EventSource::Unknown,
                UIInputEvent::Touch,
                UIInputSourceType::TouchScreen,
                UIInputToolType::Mouse,
                303,
            ),
            (
                EventSource::Touchpad,
                UIInputEvent::Mouse,
                UIInputSourceType::Mouse,
                UIInputToolType::Touchpad,
                304,
            ),
            (
                EventSource::Unknown,
                UIInputEvent::Mouse,
                UIInputSourceType::Mouse,
                UIInputToolType::Finger,
                305,
            ),
        ];

        for (xc_source, event_type, source_type, tool_type, timestamp) in purged_cases {
            queue
                .push(
                    &owner,
                    crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                        xc_source,
                        2,
                        TouchEvent::Down,
                        timestamp,
                    ))),
                )
                .unwrap();
            let meta = crate::input::ArkUiTouchMeta {
                event_type,
                source_type,
                tool_type,
                device_id: None,
            };
            assert!(queue
                .reconcile_touch(&owner, timestamp, meta, |_| {
                    panic!("mouse touch must be purged before enrichment")
                })
                .unwrap());
            assert!(queue.pop().unwrap().is_none());
        }
    }

    #[test]
    fn touch_reconciliation_preserves_degraded_touchpad_releases_and_retires_contact_ids() {
        use ohos_arkui_binding::arkui_input_binding::{
            UIInputEvent, UIInputSourceType, UIInputToolType,
        };
        use ohos_xcomponent_binding::{EventSource, TouchEvent, TouchPointData, TouchPointTool};

        let queue = InputQueue::<crate::InputEvent>::default();
        let owner = queue.activate("main").unwrap();

        let make_touch = |source: EventSource, id: i32, event_type: TouchEvent, timestamp: i64| {
            crate::TouchInputData {
                source,
                id,
                screen_x: 10.0,
                screen_y: 20.0,
                x: 10.0,
                y: 20.0,
                event_type,
                size: 1.0,
                force: 0.5,
                device_id: 0,
                timestamp,
                touch_points: vec![TouchPointData {
                    id,
                    event_tool_type: TouchPointTool::Unknown,
                    ..Default::default()
                }],
                num_points: 1,
                stylus: None,
            }
        };

        let touchpad_meta = crate::input::ArkUiTouchMeta {
            event_type: UIInputEvent::Touch,
            source_type: UIInputSourceType::Mouse,
            tool_type: UIInputToolType::Touchpad,
            device_id: None,
        };
        let degraded_unknown_meta = crate::input::ArkUiTouchMeta {
            event_type: UIInputEvent::Touch,
            source_type: UIInputSourceType::Mouse,
            tool_type: UIInputToolType::Unknown,
            device_id: None,
        };
        let explicit_clickpad_mouse_meta = crate::input::ArkUiTouchMeta {
            event_type: UIInputEvent::Mouse,
            source_type: UIInputSourceType::Mouse,
            tool_type: UIInputToolType::Touchpad,
            device_id: None,
        };

        // 1. EventSource::Touchpad Down -> Move -> Up(degraded Unknown): all 3 preserved in order.
        for (ev_type, ts, meta) in [
            (TouchEvent::Down, 401, touchpad_meta),
            (TouchEvent::Move, 402, touchpad_meta),
            (TouchEvent::Up, 403, degraded_unknown_meta),
        ] {
            queue
                .push(
                    &owner,
                    crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                        EventSource::Touchpad,
                        7,
                        ev_type,
                        ts,
                    ))),
                )
                .unwrap();
            assert!(queue
                .reconcile_touch(&owner, ts, meta, |t| t.device_id = 55)
                .unwrap());
        }
        for expected in [TouchEvent::Down, TouchEvent::Move, TouchEvent::Up] {
            let (_, ev, _) = input(queue.pop().unwrap());
            let crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(t)) = ev else {
                panic!("expected touch");
            };
            assert_eq!(t.event_type, expected);
            assert_eq!(t.device_id, 55);
        }
        assert!(queue.pop().unwrap().is_none());

        // 2. EventSource::Unknown Down(Touchpad) -> Up(Unknown) preserves both and retires id,
        //    so a later unrelated Down(Unknown) with the same id is purged.
        for (ev_type, ts, meta) in [
            (TouchEvent::Down, 501, touchpad_meta),
            (TouchEvent::Up, 502, degraded_unknown_meta),
        ] {
            queue
                .push(
                    &owner,
                    crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                        EventSource::Unknown,
                        9,
                        ev_type,
                        ts,
                    ))),
                )
                .unwrap();
            assert!(queue
                .reconcile_touch(&owner, ts, meta, |t| t.device_id = 66)
                .unwrap());
        }
        for expected in [TouchEvent::Down, TouchEvent::Up] {
            let (_, ev, _) = input(queue.pop().unwrap());
            let crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(t)) = ev else {
                panic!("expected touch");
            };
            assert_eq!(t.event_type, expected);
            assert_eq!(t.device_id, 66);
        }
        // Contact 9 is retired; a new Down(Unknown) + Up(Unknown) must both be purged.
        for (ev_type, ts) in [(TouchEvent::Down, 503), (TouchEvent::Up, 504)] {
            queue
                .push(
                    &owner,
                    crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                        EventSource::Unknown,
                        9,
                        ev_type,
                        ts,
                    ))),
                )
                .unwrap();
            assert!(queue
                .reconcile_touch(&owner, ts, degraded_unknown_meta, |_| {
                    panic!("retired/mouse-synthesized contact must be purged")
                })
                .unwrap());
            assert!(queue.pop().unwrap().is_none());
        }

        // 3. Down(Touchpad) -> Cancel(Unknown) also preserves Cancel and retires contact id.
        for (ev_type, ts, meta) in [
            (TouchEvent::Down, 601, touchpad_meta),
            (TouchEvent::Cancel, 602, degraded_unknown_meta),
        ] {
            queue
                .push(
                    &owner,
                    crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                        EventSource::Unknown,
                        12,
                        ev_type,
                        ts,
                    ))),
                )
                .unwrap();
            assert!(queue.reconcile_touch(&owner, ts, meta, |_| {}).unwrap());
        }
        for expected in [TouchEvent::Down, TouchEvent::Cancel] {
            let (_, ev, _) = input(queue.pop().unwrap());
            let crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(t)) = ev else {
                panic!("expected touch");
            };
            assert_eq!(t.event_type, expected);
        }

        // 4. Explicit UIInputEvent::Mouse (1-finger touchpad clickpad) is always purged even
        //    when EventSource::Touchpad or an active contact id is present.
        queue
            .push(
                &owner,
                crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                    EventSource::Touchpad,
                    15,
                    TouchEvent::Down,
                    701,
                ))),
            )
            .unwrap();
        assert!(queue
            .reconcile_touch(&owner, 701, explicit_clickpad_mouse_meta, |_| {
                panic!("UIInputEvent::Mouse clickpad touch must be purged")
            })
            .unwrap());
        assert!(queue.pop().unwrap().is_none());
    }

    #[test]
    fn touch_reconciliation_isolates_touchscreen_fingers_from_concurrent_mouse_and_retires_on_unenriched_pop(
    ) {
        use ohos_arkui_binding::arkui_input_binding::{
            UIInputEvent, UIInputSourceType, UIInputToolType,
        };
        use ohos_xcomponent_binding::{EventSource, TouchEvent, TouchPointData, TouchPointTool};

        let queue = InputQueue::<crate::InputEvent>::default();
        let owner = queue.activate("main").unwrap();

        let make_touch = |source: EventSource,
                          device_id: i64,
                          id: i32,
                          event_type: TouchEvent,
                          timestamp: i64| crate::TouchInputData {
            source,
            id,
            screen_x: 10.0,
            screen_y: 20.0,
            x: 10.0,
            y: 20.0,
            event_type,
            size: 1.0,
            force: 0.5,
            device_id,
            timestamp,
            touch_points: vec![TouchPointData {
                id,
                event_tool_type: TouchPointTool::Unknown,
                ..Default::default()
            }],
            num_points: 1,
            stylus: None,
        };

        let touchscreen_meta = crate::input::ArkUiTouchMeta {
            event_type: UIInputEvent::Touch,
            source_type: UIInputSourceType::TouchScreen,
            tool_type: UIInputToolType::Finger,
            device_id: Some(1),
        };
        let touchpad_meta = crate::input::ArkUiTouchMeta {
            event_type: UIInputEvent::Touch,
            source_type: UIInputSourceType::Mouse,
            tool_type: UIInputToolType::Touchpad,
            device_id: Some(5),
        };
        let degraded_unknown_meta = crate::input::ArkUiTouchMeta {
            event_type: UIInputEvent::Touch,
            source_type: UIInputSourceType::Mouse,
            tool_type: UIInputToolType::Unknown,
            device_id: None,
        };

        // 1. Touchscreen finger (device_id=1, id=0) held down must NOT allow concurrent
        //    mouse-synthesized Unknown-tool clicks (whether device_id=2 or even device_id=1,
        //    id=0) to leak Up through active_touch_contacts.
        queue
            .push(
                &owner,
                crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                    EventSource::Touchscreen,
                    1,
                    0,
                    TouchEvent::Down,
                    801,
                ))),
            )
            .unwrap();
        assert!(queue
            .reconcile_touch(&owner, 801, touchscreen_meta, |_| {})
            .unwrap());
        let (_, ev, _) = input(queue.pop().unwrap());
        assert!(matches!(
            ev,
            crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(t))
                if t.event_type == TouchEvent::Down && t.id == 0
        ));

        for (mouse_device_id, down_ts, up_ts) in [(2, 802, 803), (1, 804, 805)] {
            for (ev_type, ts) in [(TouchEvent::Down, down_ts), (TouchEvent::Up, up_ts)] {
                queue
                    .push(
                        &owner,
                        crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(
                            make_touch(EventSource::Unknown, mouse_device_id, 0, ev_type, ts),
                        )),
                    )
                    .unwrap();
                assert!(queue
                    .reconcile_touch(&owner, ts, degraded_unknown_meta, |_| {
                        panic!("concurrent mouse {ev_type:?} must be purged")
                    })
                    .unwrap());
                assert!(queue.pop().unwrap().is_none());
            }
        }

        // 2. Different device_id on touchpad vs mouse must not collide even with identical id=0.
        queue
            .push(
                &owner,
                crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                    EventSource::Unknown,
                    5,
                    0,
                    TouchEvent::Down,
                    901,
                ))),
            )
            .unwrap();
        assert!(queue
            .reconcile_touch(&owner, 901, touchpad_meta, |_| {})
            .unwrap());
        let _ = input(queue.pop().unwrap());

        for (ev_type, ts) in [(TouchEvent::Down, 902), (TouchEvent::Up, 903)] {
            queue
                .push(
                    &owner,
                    crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                        EventSource::Unknown,
                        9,
                        0,
                        ev_type,
                        ts,
                    ))),
                )
                .unwrap();
            assert!(queue
                .reconcile_touch(&owner, ts, degraded_unknown_meta, |_| {
                    panic!("mouse from different device_id must be purged")
                })
                .unwrap());
            assert!(queue.pop().unwrap().is_none());
        }

        // 3. Unenriched Up drained directly via pop() retires (device_id=5, id=0), so a later
        //    mouse-synthesized Down + Up with (device_id=5, id=0) has both Down and Up purged.
        queue
            .push(
                &owner,
                crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                    EventSource::Unknown,
                    5,
                    0,
                    TouchEvent::Up,
                    904,
                ))),
            )
            .unwrap();
        let (_, popped_up, _) = input(queue.pop().unwrap());
        assert!(matches!(
            popped_up,
            crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(t))
                if t.event_type == TouchEvent::Up && t.device_id == 5 && t.id == 0
        ));

        for (ev_type, ts) in [(TouchEvent::Down, 905), (TouchEvent::Up, 906)] {
            queue
                .push(
                    &owner,
                    crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(make_touch(
                        EventSource::Unknown,
                        5,
                        0,
                        ev_type,
                        ts,
                    ))),
                )
                .unwrap();
            assert!(queue
                .reconcile_touch(&owner, ts, degraded_unknown_meta, |_| {
                    panic!("post-unenriched-pop mouse {ev_type:?} must be purged")
                })
                .unwrap());
            assert!(queue.pop().unwrap().is_none());
        }
    }

    #[test]
    fn touch_reconciliation_handles_unknown_terminal_sequence_ordering_and_arkui_device_ids() {
        use ohos_arkui_binding::arkui_input_binding::{
            UIInputEvent, UIInputSourceType, UIInputToolType,
        };
        use ohos_xcomponent_binding::{EventSource, TouchEvent};

        let queue = InputQueue::<crate::InputEvent>::default();
        let owner = queue.activate("main").unwrap();

        let push_raw = |ts: i64, ev: TouchEvent| {
            let touch = crate::TouchInputData {
                source: EventSource::Unknown,
                id: 0,
                screen_x: 10.0,
                screen_y: 20.0,
                x: 10.0,
                y: 20.0,
                event_type: ev,
                size: 1.0,
                force: 0.5,
                device_id: 0,
                timestamp: ts,
                touch_points: Vec::new(),
                num_points: 0,
                stylus: None,
            };
            queue
                .push(
                    &owner,
                    crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(touch)),
                )
                .unwrap();
        };

        let send = |ts: i64,
                    ev: TouchEvent,
                    source_type: UIInputSourceType,
                    tool_type: UIInputToolType,
                    arkui_device_id: i32| {
            push_raw(ts, ev);
            let meta = crate::input::ArkUiTouchMeta {
                event_type: UIInputEvent::Touch,
                source_type,
                tool_type,
                device_id: Some(arkui_device_id),
            };
            assert!(queue
                .reconcile_touch(&owner, ts, meta, |touch| {
                    touch.apply_touch_enrichment(Some(arkui_device_id), tool_type, None);
                })
                .unwrap());
        };

        // 1. Accepted terminal Up with (Unknown, Unknown) metadata still retires the contact key.
        send(
            1,
            TouchEvent::Down,
            UIInputSourceType::Mouse,
            UIInputToolType::Touchpad,
            1,
        );
        assert!(queue.pop().unwrap().is_some());
        send(
            2,
            TouchEvent::Up,
            UIInputSourceType::Unknown,
            UIInputToolType::Unknown,
            1,
        );
        assert!(queue.pop().unwrap().is_some());
        send(
            3,
            TouchEvent::Down,
            UIInputSourceType::Mouse,
            UIInputToolType::Unknown,
            1,
        );
        assert!(queue.pop().unwrap().is_none());
        send(
            4,
            TouchEvent::Up,
            UIInputSourceType::Mouse,
            UIInputToolType::Unknown,
            1,
        );
        assert!(queue.pop().unwrap().is_none());

        // 2. Popping an older unenriched Up must not retire a newer Down queued behind it.
        send(
            10,
            TouchEvent::Down,
            UIInputSourceType::Mouse,
            UIInputToolType::Touchpad,
            1,
        );
        assert!(queue.pop().unwrap().is_some());
        push_raw(11, TouchEvent::Up);
        send(
            12,
            TouchEvent::Down,
            UIInputSourceType::Mouse,
            UIInputToolType::Touchpad,
            1,
        );
        assert!(queue.pop().unwrap().is_some()); // pops unenriched Up (ts=11)
        assert!(queue.pop().unwrap().is_some()); // pops enriched Down (ts=12)
        send(
            13,
            TouchEvent::Up,
            UIInputSourceType::Mouse,
            UIInputToolType::Unknown,
            1,
        );
        assert!(queue.pop().unwrap().is_some()); // degraded Up for ts=12 preserved and retired

        // 3. Distinct ArkUI device_id prevents unrelated mouse Up from matching placeholder (0, 0).
        send(
            20,
            TouchEvent::Down,
            UIInputSourceType::Mouse,
            UIInputToolType::Touchpad,
            1,
        );
        assert!(queue.pop().unwrap().is_some());
        send(
            21,
            TouchEvent::Down,
            UIInputSourceType::Mouse,
            UIInputToolType::Unknown,
            2,
        );
        assert!(queue.pop().unwrap().is_none());
        send(
            22,
            TouchEvent::Up,
            UIInputSourceType::Mouse,
            UIInputToolType::Unknown,
            2,
        );
        assert!(queue.pop().unwrap().is_none());
        // Touchpad's own degraded Up on ArkUI device 1 still succeeds and retires (0, 0).
        send(
            23,
            TouchEvent::Up,
            UIInputSourceType::Mouse,
            UIInputToolType::Unknown,
            1,
        );
        assert!(queue.pop().unwrap().is_some());
    }
}
