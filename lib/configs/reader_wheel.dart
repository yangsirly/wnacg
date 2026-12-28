import '../basic/methods.dart';

enum ReaderWheelMode { page, distance }

const _modeProperty = "readerWheelMode";
const _eventsProperty = "readerWheelEventsPerPage";
const _stepProperty = "readerWheelStepPercent";
const _noAnimationProperty = "readerWheelNoAnimation";

late ReaderWheelMode _mode;
late int _eventsPerPage;
late int _stepPercent;
late bool _wheelNoAnimation;

ReaderWheelMode get readerWheelMode => _mode;

int get readerWheelEventsPerPage => _eventsPerPage;

int get readerWheelStepPercent => _stepPercent;

double get readerWheelStepFraction => _stepPercent / 100;

bool readerWheelNoAnimation() => _wheelNoAnimation;

Future<void> initReaderWheel() async {
  _mode = (await methods.loadProperty(k: _modeProperty)) == "distance"
      ? ReaderWheelMode.distance
      : ReaderWheelMode.page;
  _eventsPerPage = _clampEvents(
    int.tryParse(await methods.loadProperty(k: _eventsProperty)) ?? 1,
  );
  _stepPercent = _clampStep(
    int.tryParse(await methods.loadProperty(k: _stepProperty)) ?? 50,
  );
  _wheelNoAnimation =
      (await methods.loadProperty(k: _noAnimationProperty)) == "true";
}

int _clampEvents(int value) => value.clamp(1, 4).toInt();

int _clampStep(int value) => value.clamp(10, 100).toInt();

String readerWheelModeLabel(ReaderWheelMode mode) =>
    mode == ReaderWheelMode.distance ? "按距离" : "按页";

Future<void> setReaderWheelMode(ReaderWheelMode value) async {
  _mode = value;
  await methods.saveProperty(
    k: _modeProperty,
    v: value == ReaderWheelMode.distance ? "distance" : "page",
  );
}

Future<void> setReaderWheelEventsPerPage(int value) async {
  _eventsPerPage = _clampEvents(value);
  await methods.saveProperty(k: _eventsProperty, v: "$_eventsPerPage");
}

Future<void> setReaderWheelStepPercent(int value) async {
  _stepPercent = _clampStep(value);
  await methods.saveProperty(k: _stepProperty, v: "$_stepPercent");
}

Future<void> setReaderWheelNoAnimation(bool value) async {
  _wheelNoAnimation = value;
  await methods.saveProperty(k: _noAnimationProperty, v: "$value");
}
