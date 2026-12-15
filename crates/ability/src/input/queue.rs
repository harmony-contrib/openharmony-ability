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

enum Entry<T> {
    Input {
        owner: InputOwner,
        value: T,
        kind: InputKind,
        enriched: bool,
    },
    Wake,
}

struct State<T> {
    owners: HashMap<String, Arc<()>>,
    events: VecDeque<Entry<T>>,
    #[cfg(feature = "keyboard")]
    current_keys: HashMap<String, Weak<AtomicU8>>,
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
        state.events.push_back(Entry::Input {
            owner: owner.clone(),
            value,
            kind,
            enriched: false,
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

    pub(crate) fn pop(&self) -> Result<Option<Delivery<T>>, &'static str> {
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
                    owner, value, kind, ..
                } => Delivery::Input {
                    owner: owner.name,
                    value,
                    ime_consumed: match kind {
                        InputKind::Ordinary => None,
                        #[cfg(feature = "keyboard")]
                        InputKind::Key(disposition) => {
                            Some(disposition.load(Ordering::Acquire) != 1)
                        }
                    },
                },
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
        is_mouse: bool,
        apply: impl FnOnce(&mut crate::TouchInputData),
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
        if is_mouse {
            state.events.remove(index);
        } else if let Some(Entry::Input {
            value: crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(touch)),
            enriched,
            ..
        }) = state.events.get_mut(index)
        {
            apply(touch);
            *enriched = true;
        }
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
        use ohos_xcomponent_binding::{EventSource, TouchEvent, TouchPointData, TouchPointTool};

        let queue = InputQueue::<crate::InputEvent>::default();
        let owner = queue.activate("main").unwrap();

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
            .reconcile_touch(&owner, 100, true, |_| panic!("mouse touch must be removed"))
            .unwrap());
        assert!(queue.pop().unwrap().is_none());

        queue
            .push(
                &owner,
                crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(unknown_touch)),
            )
            .unwrap();
        assert!(queue
            .reconcile_touch(&owner, 100, false, |touch| {
                touch.device_id = 42;
                touch.stylus = Some(crate::StylusInputData {
                    pressure: 0.75,
                    tilt_x: 5.0,
                    tilt_y: -5.0,
                    rotation: Some(12.0),
                });
            })
            .unwrap());
        assert!(!queue.reconcile_touch(&owner, 100, true, |_| {}).unwrap());

        let (_, event, _) = input(queue.pop().unwrap());
        let crate::InputEvent::XComponent(crate::XComponentInputEvent::Touch(touch)) = event else {
            panic!("expected touch event");
        };
        assert_eq!(touch.device_id, 42);
        assert!(touch.stylus.is_some());
    }
}
