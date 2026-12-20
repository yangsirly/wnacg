import 'package:flutter/material.dart';
import 'content_error.dart';
import 'content_loading.dart';

class ContentBuilder<T> extends StatelessWidget {
  final Future<T> future;
  final Future<dynamic> Function() onRefresh;
  final AsyncWidgetBuilder<T> successBuilder;
  final WidgetBuilder? loadingBuilder;
  final String loadingLabel;

  const ContentBuilder({
    Key? key,
    required this.future,
    required this.onRefresh,
    required this.successBuilder,
    this.loadingBuilder,
    this.loadingLabel = '加载中',
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<T>(
      future: future,
      builder: (BuildContext context, AsyncSnapshot<T> snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return loadingBuilder?.call(context) ??
              ContentLoading(label: loadingLabel);
        }
        if (snapshot.hasError) {
          return ContentError(
            error: snapshot.error,
            stackTrace: snapshot.stackTrace,
            onRefresh: onRefresh,
          );
        }
        return successBuilder(context, snapshot);
      },
    );
  }
}
