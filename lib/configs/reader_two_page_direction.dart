import '../basic/methods.dart';
import 'enum_config_helper.dart';

enum ReaderTwoPageDirection { closeTo, pullAway, eachCentered }

const _propertyName = "readerTwoPageDirection";
late ReaderTwoPageDirection _readerTwoPageDirection;

Future<void> initReaderTwoPageDirection() async {
  _readerTwoPageDirection = parseEnumValue(
    await methods.loadProperty(k: _propertyName),
    ReaderTwoPageDirection.values,
    ReaderTwoPageDirection.closeTo,
  );
}

ReaderTwoPageDirection get currentReaderTwoPageDirection =>
    _readerTwoPageDirection;

String readerTwoPageDirectionName(ReaderTwoPageDirection direction) {
  switch (direction) {
    case ReaderTwoPageDirection.closeTo:
      return "靠近(中间贴合)";
    case ReaderTwoPageDirection.pullAway:
      return "远离(两侧贴合)";
    case ReaderTwoPageDirection.eachCentered:
      return "各自居中";
  }
}

Future<void> setReaderTwoPageDirection(ReaderTwoPageDirection value) async {
  _readerTwoPageDirection = value;
  await methods.saveProperty(k: _propertyName, v: '$value');
}
