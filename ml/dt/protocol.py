"""Enums shared with the firmware and app. Mirror of dt_protocol.h."""
from enum import IntEnum

PROTOCOL_VERSION = 1


class StepClass(IntEnum):
    NONE = 0
    IN_PLACE = 1
    FORWARD = 2
    BACK = 3
    SIDE_OUT = 4
    CROSS = 5          # inward past the other foot, in front of it
    KICK = 6
    SIDE_IN = 7        # inward to close up beside the other foot, not crossing
    # Diagonals; out/in relative to the midline like side_out/side_in.
    FORWARD_OUT = 8
    FORWARD_IN = 9
    BACK_OUT = 10
    BACK_IN = 11
    CROSS_BEHIND = 12  # inward past the other foot, behind it
    # A step on which the foot turns a quarter (the Electric Slide's turn to the
    # next wall, and the other foot's step after it): out = away from the other
    # foot (left on the left foot), in = towards it. Decided by the foot's rotation
    # in the swing (rules.c), whatever way it travelled.
    TURN_OUT = 13
    TURN_IN = 14


class Verdict(IntEnum):
    UNJUDGED = 0
    CORRECT = 1
    OFF_BEAT = 2
    WRONG_STEP = 3
    MISSED = 4
    EXTRA = 5


CLASS_NAMES = {
    "none": StepClass.NONE,
    "in_place": StepClass.IN_PLACE,
    "forward": StepClass.FORWARD,
    "back": StepClass.BACK,
    "side_out": StepClass.SIDE_OUT,
    "cross": StepClass.CROSS,
    "kick": StepClass.KICK,
    "side_in": StepClass.SIDE_IN,
    "forward_out": StepClass.FORWARD_OUT,
    "forward_in": StepClass.FORWARD_IN,
    "back_out": StepClass.BACK_OUT,
    "back_in": StepClass.BACK_IN,
    "cross_behind": StepClass.CROSS_BEHIND,
    "turn_out": StepClass.TURN_OUT,
    "turn_in": StepClass.TURN_IN,
}
N_CLASSES = len(StepClass)
