"""Telling the other people on a call apart, and remembering their voices.

The call audio ("them" track) is split into voices with a local speaker-diarization
model (sherpa-onnx: pyannote segmentation + a CAM++ speaker-embedding model, both small
ONNX files, no account needed). Each voice gets a label ("Speaker 1", ...) or, when
remembered voices are on and it matches one, that person's name. A per-recording
``speakers.json`` lists the voices so they can be named after the call.
"""
