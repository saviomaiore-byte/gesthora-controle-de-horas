"""One mutually exclusive decision for each native collector sample."""

import native_collector as native


def arbitrate(observation, media_sessions, previous_state=''):
    if observation.state not in ('active', 'idle'):
        return observation
    candidates = [item for item in media_sessions
                  if item.get('browser') in ('edge', 'chrome')
                  and item.get('kind') in ('meeting', 'video')
                  and item.get('session_id')]
    # Two independent players cannot be assigned to one observed second.
    if len(candidates) != 1:
        if previous_state == 'passive' and (
                observation.state == 'idle' or observation.idle_seconds >= 4):
            return native.Observation(observation.app, observation.title, 'idle')
        return observation
    media = candidates[0]
    foreground_browser = native.canonical_app(observation.app)
    same_window = media.get('focused') and foreground_browser == media['browser']
    if observation.state == 'idle':
        if same_window:
            return native.Observation(observation.app, observation.title,
                                      'passive', media=media)
        if previous_state == 'passive':
            return native.Observation(observation.app, observation.title, 'idle')
        return observation
    if same_window and observation.idle_seconds >= 4:
        return native.Observation(observation.app, observation.title,
                                  'passive', media=media)
    if not same_window and not media.get('focused'):
        # Keep both candidate contexts, but withhold the seconds from sync
        # until the user chooses one. The browser does not get a second copy.
        return native.Observation(observation.app, observation.title,
                                  'overlap', media=media)
    return observation
