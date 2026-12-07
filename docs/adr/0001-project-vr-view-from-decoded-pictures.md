# Project VR views directly from decoded pictures

FrameScrub stores decoded source pictures in its playback cache and projects only the requested view with a shared Metal renderer for playback, previews and frame export. This preserves the existing decoding and playback clock and lets a paused view rotate from the retained source picture. Normalizing every picture into a common spherical texture first would add a full-picture pass and extra memory traffic to playback.
