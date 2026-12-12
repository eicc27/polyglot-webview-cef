// Modified by Polyglot Contributors (2026) from hlwhl/webview_cef (Apache-2.0):
// explicit click-to-focus isolation, IME guard, and wheel/trackpad scroll normalization.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

import 'webview_manager.dart';
import 'webview_events_listener.dart';
import 'webview_javascript.dart';
import 'webview_textinput.dart';
import 'webview_tooltip.dart';

// CEF key event types
const int keyEventRawKeyDown = 0;
const int keyEventKeyDown = 1;
const int keyEventKeyUp = 2;
const int keyEventChar = 3;

// CEF event flags
const int eventFlagNone = 0;
const int eventFlagCapsLockOn = 1 << 0;
const int eventFlagShiftDown = 1 << 1;
const int eventFlagControlDown = 1 << 2;
const int eventFlagAltDown = 1 << 3;
const int eventFlagLeftMouseButton = 1 << 4;
const int eventFlagMiddleMouseButton = 1 << 5;
const int eventFlagRightMouseButton = 1 << 6;
const int eventFlagCommandDown = 1 << 7;
const int eventFlagNumLockOn = 1 << 8;
const int eventFlagIsKeyPad = 1 << 9;
const int eventFlagIsLeft = 1 << 10;
const int eventFlagIsRight = 1 << 11;

/// Order matches the native side: 0=down, 1=up, 2=move, 3=cancel.
enum _TouchType { down, up, move, cancel }

class WebViewController extends ValueNotifier<bool> {
  WebViewController(this._pluginChannel, this._index, {Widget? loading})
      : super(false) {
    _loadingWidget = loading;
  }
  final MethodChannel _pluginChannel;
  Widget? _loadingWidget;

  late WebView _webviewWidget;
  Widget get webviewWidget => _webviewWidget;
  Widget get loadingWidget => _loadingWidget ?? const Text("loading...");

  // Created eagerly so [ready] and anything chained off it are usable before
  // [initialize] is called — registering channels up front needs that.
  Completer<void> _creatingCompleter = Completer<void>();
  Future<void> get ready => _creatingCompleter.future;
  bool _initializeStarted = false;
  bool _initializing = false;
  // [_browserId] is `late`; this says whether the platform side has handed one
  // back yet, because reading it before that throws.
  bool _browserCreated = false;
  bool _isDisposed = false;
  bool _focusEditable = false;

  final int _index;
  late int _browserId;
  late int _textureId;
  int? get browserId => _browserCreated ? _browserId : null;
  final Map<String, JavascriptChannel> _javascriptChannels =
      <String, JavascriptChannel>{};
  Map<String, JavascriptChannel> get javascriptChannels => _javascriptChannels;
  WebviewEventsListener? _listener;
  WebviewEventsListener? get listener => _listener;

  get onJavascriptChannelMessage => (final String channelName,
          final String message,
          final String callbackId,
          final String frameId,
          final String frameUrl,
          final bool isMainFrame) {
        if (_javascriptChannels.containsKey(channelName)) {
          _javascriptChannels[channelName]!.onMessageReceived(JavascriptMessage(
              message, callbackId, frameId,
              frameUrl: frameUrl, isMainFrame: isMainFrame));
        } else {
          debugPrint('Channel "$channelName" is not exists');
        }
      };

  get onToolTip => _onToolTip;
  get onCursorChanged => _onCursorChanged;
  get onFocusedNodeChangeMessage => _onFocusedNodeChangeMessage;
  get onImeCompositionRangeChangedMessage =>
      _onImeCompositionRangeChangedMessage;

  /// Attaches this controller to a CEF popup browser that native code already
  /// created (via `OnBeforePopup` returning `false`) so `window.open()`,
  /// `popup.location = ...`, SAML POST forms, and `window.opener` stay intact.
  void attachExisting(int browserId, int textureId) {
    if (_isDisposed || _browserCreated) {
      return;
    }
    _browserId = browserId;
    _textureId = textureId;
    _browserCreated = true;
    _initializeStarted = true;
    _webviewWidget = WebView(this);
    value = true;
    if (!_creatingCompleter.isCompleted) {
      _creatingCompleter.complete();
    }
  }

  /// Initializes the underlying platform view.
  Future<void> initialize(String url) async {
    if (_isDisposed) {
      return Future<void>.value();
    }
    // A second call while one is running would create a second browser, orphan
    // the first and complete the same completer twice. It joins the first instead.
    if (_initializing) {
      return _creatingCompleter.future;
    }
    // Only replace it on a re-initialize; the first one is created with the
    // controller so callers can chain off [ready] before this point.
    if (_creatingCompleter.isCompleted) {
      _creatingCompleter = Completer<void>();
    }
    _initializeStarted = true;
    _initializing = true;
    try {
      await WebviewManager().ready;
      List args = await _pluginChannel.invokeMethod('create', url);
      _browserId = args[0] as int;
      _textureId = args[1] as int;
      _browserCreated = true;
      WebviewManager().onBrowserCreated(_index, _browserId);
      await Future.delayed(const Duration(milliseconds: 50));
      _webviewWidget = WebView(this);
      value = true;
      // Channels registered before initialize() have had no browser to inject
      // their globals into until now. Driven from here rather than chained off
      // [_creatingCompleter]: a failed attempt replaces that completer, so a
      // continuation captured earlier is dropped and the retry that succeeds
      // would inject nothing.
      if (_javascriptChannels.isNotEmpty) {
        await _pluginChannel.invokeMethod('setJavaScriptChannels',
            [_browserId, _javascriptChannels.keys.toList()]);
      }
      _creatingCompleter.complete();
    } catch (e, stackTrace) {
      // Any error, not only a PlatformException: one left uncaught would leave
      // the completer pending, and dispose() waits on it
      _creatingCompleter.completeError(e, stackTrace);
    } finally {
      _initializing = false;
    }
    return _creatingCompleter.future;
  }

  setWebviewListener(WebviewEventsListener listener) {
    _listener = listener;
  }

  @override
  Future<void> dispose() async {
    // Waiting on the completer is only meaningful once initialize() has begun;
    // it is created with the controller, so on a never-initialized (or
    // failed-early) controller this would otherwise never settle.
    if (_initializeStarted) {
      try {
        await _creatingCompleter.future;
      } catch (_) {
        // initialize() failed; there is still local state to tear down.
      }
    }
    if (!_isDisposed) {
      _isDisposed = true;
      if (_browserCreated) {
        WebviewManager().removeWebView(_browserId);
        await _pluginChannel.invokeMethod('close', _browserId);
      } else {
        // Never initialized, or initialize() failed before 'create' returned:
        // there is no browser to close and _browserId is unset, so reading it
        // here would throw. Drop the pending registration instead.
        WebviewManager().removePendingWebView(_index);
      }
    }
    super.dispose();
  }

  /// Loads the given [url].
  Future<void> loadUrl(String url) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('loadUrl', [_browserId, url]);
  }

  /// Reloads the current document.
  Future<void> reload() async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('reload', _browserId);
  }

  Future<void> goForward() async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('goForward', _browserId);
  }

  Future<void> goBack() async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('goBack', _browserId);
  }

  Future<void> openDevTools() async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('openDevTools', _browserId);
  }

  Future<void> imeSetComposition(String composingText) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel
        .invokeMethod('imeSetComposition', [_browserId, composingText]);
  }

  Future<void> imeCommitText(String composingText) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel
        .invokeMethod('imeCommitText', [_browserId, composingText]);
  }

  Future<void> setClientFocus(bool focus) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('setClientFocus', [_browserId, focus]);
  }

  /// Sends a key event to CEF. Used on platforms without native key support (eLinux).
  Future<void> sendKeyEvent(int type, int keyCode, int modifiers, int character,
      int unmodifiedCharacter) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('sendKeyEvent', [
      _browserId,
      type,
      keyCode,
      modifiers,
      character,
      unmodifiedCharacter
    ]);
  }

  /// Registers [channels] to receive messages from page JavaScript.
  ///
  /// Safe to call before [initialize]. Registration is Dart-side routing, and
  /// [initialize] is what starts the page loading — so requiring a live browser
  /// here would mean a script on the page could send a message before its
  /// handler exists, and that message would be dropped.
  Future<void> setJavaScriptChannels(Set<JavascriptChannel> channels) async {
    if (_isDisposed) {
      return;
    }
    _assertJavascriptChannelNamesAreUnique(channels);

    for (var channel in channels) {
      _javascriptChannels[channel.name] = channel;
    }

    // Injecting the channel-name globals needs a browser, and there is none
    // yet. [initialize] injects every registered channel once it has one;
    // nothing is lost meanwhile, because inbound routing is already live.
    if (!value) {
      return;
    }

    return _pluginChannel.invokeMethod('setJavaScriptChannels',
        [_browserId, _extractJavascriptChannelNames(channels).toList()]);
  }

  Future<void> sendJavaScriptChannelCallBack(
      bool error, String result, String callbackId, String frameId) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('sendJavaScriptChannelCallBack',
        [error, result, callbackId, _browserId, frameId]);
  }

  Future<void> executeJavaScript(String code) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('executeJavaScript', [_browserId, code]);
  }

  Future<dynamic> evaluateJavascript(String code) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel
        .invokeMethod('evaluateJavascript', [_browserId, code]);
  }

  /// Moves the virtual cursor to [position].
  Future<void> _cursorMove(Offset position) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod(
        'cursorMove', [_browserId, position.dx.round(), position.dy.round()]);
  }

  Future<void> _cursorDragging(Offset position) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('cursorDragging',
        [_browserId, position.dx.round(), position.dy.round()]);
  }

  Future<void> _cursorClickDown(Offset position) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('cursorClickDown',
        [_browserId, position.dx.round(), position.dy.round()]);
  }

  Future<void> _cursorClickUp(Offset position) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('cursorClickUp',
        [_browserId, position.dx.round(), position.dy.round()]);
  }

  /// Forwards a real touch contact to CEF.
  ///
  /// [ev.pointer] is the Flutter pointer id, which CEF uses to track
  /// concurrent contacts, so passing it through unchanged is what gives
  /// multi-touch. Deliberately separate from the cursor* methods so the page
  /// receives touch events rather than synthesised mouse ones.
  Future<void> _sendTouchEvent(_TouchType type, PointerEvent ev) async {
    // Touch can arrive while the browser is still being created; drop it
    // rather than assert. The native side ignores moves/releases for presses
    // it never saw.
    if (_isDisposed || !value) {
      return;
    }
    return _pluginChannel.invokeMethod('sendTouchEvent', [
      _browserId,
      type.index,
      ev.pointer,
      ev.localPosition.dx,
      ev.localPosition.dy,
      ev.radiusMajor,
      ev.radiusMinor,
    ]);
  }

  /// Sets the horizontal and vertical scroll delta.
  Future<void> _setScrollDelta(Offset position, int dx, int dy) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel.invokeMethod('setScrollDelta',
        [_browserId, position.dx.round(), position.dy.round(), dx, dy]);
  }

  /// Sets the surface size to the provided [size].
  Future<void> _setSize(double dpi, Size size) async {
    if (_isDisposed) {
      return;
    }
    assert(value);
    return _pluginChannel
        .invokeMethod('setSize', [_browserId, dpi, size.width, size.height]);
  }

  Set<String> _extractJavascriptChannelNames(Set<JavascriptChannel> channels) {
    final Set<String> channelNames =
        channels.map((JavascriptChannel channel) => channel.name).toSet();
    return channelNames;
  }

  void _assertJavascriptChannelNamesAreUnique(
      final Set<JavascriptChannel>? channels) {
    if (channels == null || channels.isEmpty) {
      return;
    }
    assert(_extractJavascriptChannelNames(channels).length == channels.length);
  }

  Function(String)? _onToolTip;
  Function(int)? _onCursorChanged;
  Function(bool editable)? _onFocusedNodeChangeMessage;
  Function(int, int, int)? _onImeCompositionRangeChangedMessage;
}

class WebView extends StatefulWidget {
  final WebViewController controller;
  final bool autofocus;

  const WebView(this.controller, {super.key, this.autofocus = false});

  /// Converts a Flutter [PointerScrollEvent.scrollDelta] (positive = scroll
  /// down/right) into CEF `SendMouseWheelEvent` coordinates (negative = scroll
  /// down/right), mapping `Shift + vertical wheel` to horizontal scroll.
  static Offset normalizePointerScrollDelta(
    Offset scrollDelta, {
    required bool shiftPressed,
  }) {
    double dx = -scrollDelta.dx;
    double dy = -scrollDelta.dy;
    if (shiftPressed && dx == 0 && dy != 0) {
      dx = dy;
      dy = 0;
    }
    return Offset(dx, dy);
  }

  @override
  WebViewState createState() => WebViewState();
}

class WebViewState extends State<WebView> with WebeViewTextInput {
  final GlobalKey _key = GlobalKey();
  String _composingText = '';
  late final _focusNode = FocusNode();
  bool isPrimaryFocus = false;
  WebviewTooltip? _tooltip;
  MouseCursor _mouseType = SystemMouseCursors.basic;
  bool? _hasNativeKeySupport;
  double _scrollRemainderX = 0.0;
  double _scrollRemainderY = 0.0;

  WebViewController get _controller => widget.controller;

  @override
  updateEditingValueWithDeltas(List<TextEditingDelta> textEditingDeltas) {
    /// Handles IME composition only
    for (var d in textEditingDeltas) {
      if (d is TextEditingDeltaInsertion) {
        // composing text
        if (d.composing.isValid) {
          _composingText += d.textInserted;
          _controller.imeSetComposition(_composingText);
        } else {
          // Directly committed text (e.g. English typing, or a commit delivered
          // as a plain insertion). Must run on every platform, including Windows.
          _controller.imeCommitText(d.textInserted);
        }
      } else if (d is TextEditingDeltaDeletion) {
        if (d.composing.isValid) {
          if (_composingText == d.textDeleted) {
            _composingText = "";
          }
          _controller.imeSetComposition(_composingText);
        }
      } else if (d is TextEditingDeltaReplacement) {
        if (d.composing.isValid) {
          // Composition is still ongoing (preedit revised).
          _composingText = d.replacementText;
          _controller.imeSetComposition(_composingText);
        } else {
          // Composition finished (a candidate was selected): commit the final
          // text. Without this the selected text was dropped and never shown.
          _controller.imeCommitText(d.replacementText);
          _composingText = '';
        }
      } else if (d is TextEditingDeltaNonTextUpdate) {
        if (_composingText.isNotEmpty) {
          _controller.imeCommitText(_composingText);
          _composingText = '';
        }
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _controller._onFocusedNodeChangeMessage = (editable) {
      _composingText = '';
      _controller._focusEditable = editable;
      if (_focusNode.hasFocus) {
        editable ? attachTextInputClient() : detachTextInputClient();
      } else {
        detachTextInputClient();
      }
    };

    _controller._onImeCompositionRangeChangedMessage = (x, y, height) {
      if (!_focusNode.hasFocus) return;
      final box = _key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null) return;
      updateIMEComposionPosition(x.toDouble(), y.toDouble(), height.toDouble(),
          box.localToGlobal(Offset.zero));
    };

    _controller._onToolTip = (final String text) {
      _tooltip ??= WebviewTooltip(_key.currentContext!);
      _tooltip?.showToolTip(text);
    };

    _controller._onCursorChanged = (int type) {
      switch (type) {
        case 0:
          _mouseType = SystemMouseCursors.basic;
          break;
        case 1:
          _mouseType = SystemMouseCursors.precise;
          break;
        case 2:
          _mouseType = SystemMouseCursors.click;
          break;
        case 3:
          _mouseType = SystemMouseCursors.text;
          break;
        case 4:
          _mouseType = SystemMouseCursors.wait;
          break;
        default:
          _mouseType = SystemMouseCursors.basic;
          break;
      }
      setState(() {});
    };

    // Check if platform has native key support (e.g., GTK on desktop Linux)
    WebviewManager().hasNativeKeySupport.then((value) {
      _hasNativeKeySupport = value;
    });

    // Report initial surface size
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _reportSurfaceSize(context));
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    // Only handle keys on platforms without native key support (eLinux)
    // Treat null as "don't handle yet" to prevent double-delivery during async gap
    if (_hasNativeKeySupport != false) {
      return KeyEventResult.ignored;
    }

    // Map Flutter key event to CEF key event
    final logicalKey = event.logicalKey;
    final character = event.character;
    
    // Convert logical key to Windows keycode
    int keyCode = _logicalKeyToWindowsKeyCode(logicalKey);
    
    // Build modifiers
    int modifiers = 0;
    if (HardwareKeyboard.instance.isShiftPressed) {
      modifiers |= eventFlagShiftDown;
    }
    if (HardwareKeyboard.instance.isControlPressed) {
      modifiers |= eventFlagControlDown;
    }
    if (HardwareKeyboard.instance.isAltPressed) {
      modifiers |= eventFlagAltDown;
    }
    
    // Determine event type
    int type;
    if (event is KeyDownEvent) {
      type = keyEventRawKeyDown;
    } else if (event is KeyUpEvent) {
      type = keyEventKeyUp;
    } else {
      return KeyEventResult.ignored;
    }
    
    // Send key event to CEF
    _controller.sendKeyEvent(
      type,
      keyCode,
      modifiers,
      character?.codeUnitAt(0) ?? 0,
      character?.codeUnitAt(0) ?? 0,
    );
    
    // Send CHAR event after RAWKEYDOWN when character is present (required for text entry)
    if (event is KeyDownEvent && character != null) {
      _controller.sendKeyEvent(
        keyEventChar,
        keyCode,
        modifiers,
        character.codeUnitAt(0),
        character.codeUnitAt(0),
      );
    }
    return KeyEventResult.handled;
  }

  int _logicalKeyToWindowsKeyCode(LogicalKeyboardKey key) {
    // Map Flutter logical keys to Windows key codes
    // This is a simplified mapping - may need to be expanded
    if (key == LogicalKeyboardKey.f12) return 0x7B;
    if (key == LogicalKeyboardKey.f1) return 0x70;
    if (key == LogicalKeyboardKey.f2) return 0x71;
    if (key == LogicalKeyboardKey.f3) return 0x72;
    if (key == LogicalKeyboardKey.f4) return 0x73;
    if (key == LogicalKeyboardKey.f5) return 0x74;
    if (key == LogicalKeyboardKey.f6) return 0x75;
    if (key == LogicalKeyboardKey.f7) return 0x76;
    if (key == LogicalKeyboardKey.f8) return 0x77;
    if (key == LogicalKeyboardKey.f9) return 0x78;
    if (key == LogicalKeyboardKey.f10) return 0x79;
    if (key == LogicalKeyboardKey.f11) return 0x7A;
    if (key == LogicalKeyboardKey.enter) return 0x0D;
    if (key == LogicalKeyboardKey.escape) return 0x1B;
    if (key == LogicalKeyboardKey.tab) return 0x09;
    if (key == LogicalKeyboardKey.backspace) return 0x08;
    if (key == LogicalKeyboardKey.delete) return 0x2E;
    if (key == LogicalKeyboardKey.insert) return 0x2D;
    if (key == LogicalKeyboardKey.home) return 0x24;
    if (key == LogicalKeyboardKey.end) return 0x23;
    if (key == LogicalKeyboardKey.pageUp) return 0x21;
    if (key == LogicalKeyboardKey.pageDown) return 0x22;
    if (key == LogicalKeyboardKey.arrowUp) return 0x26;
    if (key == LogicalKeyboardKey.arrowDown) return 0x28;
    if (key == LogicalKeyboardKey.arrowLeft) return 0x25;
    if (key == LogicalKeyboardKey.arrowRight) return 0x27;
    
    // For alphanumeric keys, use the key label
    final keyLabel = key.keyLabel;
    if (keyLabel.length == 1) {
      final charCode = keyLabel.codeUnitAt(0);
      if (charCode >= 0x41 && charCode <= 0x5A) {
        // A-Z
        return charCode;
      }
      if (charCode >= 0x30 && charCode <= 0x39) {
        // 0-9
        return charCode;
      }
    }
    
    // Default fallback
    return 0;
  }

  @override
  void dispose() {
    _composingText = '';
    detachTextInputClient();
    if (_controller.value && !_controller._isDisposed) {
      unawaited(_controller.setClientFocus(false));
    }
    _controller._onFocusedNodeChangeMessage = null;
    _controller._onImeCompositionRangeChangedMessage = null;
    _controller._onToolTip = null;
    _controller._onCursorChanged = null;
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: widget.autofocus,
      focusNode: _focusNode,
      canRequestFocus: true,
      skipTraversal: !widget.autofocus,
      debugLabel: "webview_cef",
      onFocusChange: (focused) {
        _composingText = '';
        if (focused) {
          _controller.setClientFocus(true);
          if (_controller._focusEditable) {
            attachTextInputClient();
          }
        } else {
          _controller.setClientFocus(false);
          detachTextInputClient();
        }
      },
      onKeyEvent: _onKeyEvent,
      child: SizedBox.expand(key: _key, child: _buildInner()),
    );
  }

  Widget _buildInner() {
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (notification) {
        _reportSurfaceSize(context);
        return true;
      },
      child: SizeChangedLayoutNotifier(
        child: Listener(
          onPointerHover: (ev) {
            _controller._cursorMove(ev.localPosition);
            _tooltip?.cursorOffset = ev.position;
          },
          onPointerDown: (ev) {
            if (!_focusNode.hasFocus) {
              _focusNode.requestFocus();
            }
            if (ev.kind == PointerDeviceKind.touch) {
              _controller._sendTouchEvent(_TouchType.down, ev);
              return;
            }
            _controller._cursorClickDown(ev.localPosition);
          },
          onPointerUp: (ev) {
            if (ev.kind == PointerDeviceKind.touch) {
              _controller._sendTouchEvent(_TouchType.up, ev);
              return;
            }
            _controller._cursorClickUp(ev.localPosition);
          },
          onPointerMove: (ev) {
            if (ev.kind == PointerDeviceKind.touch) {
              _controller._sendTouchEvent(_TouchType.move, ev);
              return;
            }
            _controller._cursorDragging(ev.localPosition);
          },
          onPointerCancel: (ev) {
            if (ev.kind == PointerDeviceKind.touch) {
              _controller._sendTouchEvent(_TouchType.cancel, ev);
            }
          },
          onPointerSignal: (signal) {
            if (signal is PointerScrollEvent) {
              GestureBinding.instance.pointerSignalResolver.register(
                signal,
                (PointerSignalEvent resolved) {
                  final scroll = resolved as PointerScrollEvent;
                  final delta = WebView.normalizePointerScrollDelta(
                    scroll.scrollDelta,
                    shiftPressed: HardwareKeyboard.instance.isShiftPressed,
                  );
                  _dispatchScroll(scroll.localPosition, delta.dx, delta.dy);
                },
              );
            }
          },
          onPointerPanZoomUpdate: (event) {
            // Trackpad panDelta already matches CEF's wheel sign convention
            // (negative = content moves up/left = scroll down/right).
            _dispatchScroll(
              event.localPosition,
              event.panDelta.dx,
              event.panDelta.dy,
            );
          },
          onPointerPanZoomEnd: (_) {
            _scrollRemainderX = 0.0;
            _scrollRemainderY = 0.0;
          },
          child: MouseRegion(
            cursor: _mouseType,
            child: Texture(textureId: _controller._textureId),
          ),
        ),
      ),
    );
  }

  void _dispatchScroll(Offset position, double cefDx, double cefDy) {
    _scrollRemainderX += cefDx;
    _scrollRemainderY += cefDy;
    final int intDx = _scrollRemainderX.truncate();
    final int intDy = _scrollRemainderY.truncate();
    if (intDx == 0 && intDy == 0) {
      return;
    }
    _scrollRemainderX -= intDx;
    _scrollRemainderY -= intDy;
    _controller._setScrollDelta(position, intDx, intDy);
  }

  void _reportSurfaceSize(BuildContext context) async {
    double dpi = MediaQuery.of(context).devicePixelRatio;
    final box = _key.currentContext?.findRenderObject() as RenderBox?;
    if (box != null) {
      await _controller.ready;
      unawaited(
          _controller._setSize(dpi, Size(box.size.width, box.size.height)));
    }
  }
}
