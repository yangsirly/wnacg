import '../basic/methods.dart';
import 'enum_config_helper.dart';

enum ReaderSliderPosition { bottom, right, left }

const _positionNames = {
  ReaderSliderPosition.bottom: '下方',
  ReaderSliderPosition.right: '右侧',
  ReaderSliderPosition.left: '左侧',
};

const _propertyName = "reader_slider_position";
late ReaderSliderPosition _readerSliderPosition;

Future<void> initReaderSliderPosition() async {
  _readerSliderPosition = parseEnumValue(
    await methods.loadProperty(k: _propertyName),
    ReaderSliderPosition.values,
    ReaderSliderPosition.bottom,
  );
}

ReaderSliderPosition get currentReaderSliderPosition => _readerSliderPosition;

String readerSliderPositionName(ReaderSliderPosition position) =>
    _positionNames[position] ?? "";

Future<void> setReaderSliderPosition(ReaderSliderPosition value) async {
  _readerSliderPosition = value;
  await methods.saveProperty(k: _propertyName, v: '$value');
}
