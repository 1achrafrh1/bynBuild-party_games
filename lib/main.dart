
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

extension SafeFirst<T> on Iterable<T> { T? get firstOrNull { final it = iterator; return it.moveNext() ? it.current : null; } }

const bg = Color(0xFF090D18), panel = Color(0xFF151D2D), gold = Color(0xFFE7B85C);
const muted = Color(0xFF9AA6BA);
void main() => runApp(const MafiaApp());

class MafiaApp extends StatelessWidget {
  const MafiaApp({super.key});
  @override Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false, title: 'Party Games',
    theme: ThemeData.dark(useMaterial3: true).copyWith(
      scaffoldBackgroundColor: bg, colorScheme: const ColorScheme.dark(primary: gold, surface: panel),
      appBarTheme: const AppBarTheme(backgroundColor: bg, foregroundColor: Colors.white),
      inputDecorationTheme: InputDecorationTheme(filled: true, fillColor: panel,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none)),
    ), home: const HomePage());
}

class P {
  String id, name, role;
  bool alive;
  P(this.id, this.name, this.role, {this.alive = true});
  Map<String,dynamic> json() => {'id':id,'name':name,'role':role,'alive':alive};
}

class GameServer {
  HttpServer? server;
  final List<P> players = [];
  final Map<String,String> tokens = {};
  final Map<String,String> actions = {};
  final Map<String,String> investigations = {};
  final List<String> history = [];
  String phase = 'lobby', message = 'في انتظار اللاعبين';
  String? lastDead, lastSaved;
  String hostToken = _token();
  int mafiaCount = 1, doctorCount = 1, detectiveCount = 1;
  int playerLimit = 6;
  String gameMode = 'mafia';
  String? winner;
  // Draw & Guess state
  int drawRound = 1;
  String? drawerId;
  String secretWord = '';
  final List<Map<String,dynamic>> drawStrokes = [];
  final Map<String,int> partyScores = {};
  final Set<String> correctGuessers = {};
  String drawMessage = 'في انتظار بدء الجولة';
  final List<String> wordBank = ['أسد','طائرة','قمر','بيتزا','دراجة','شجرة','هاتف','سمكة','مظلة','سيارة','كرة قدم','نظارة','ساعة','فراشة','قلعة','كتاب','تفاحة','سفينة','مصباح','روبوت'];
  // UNO state
  final Map<String,List<Map<String,dynamic>>> unoHands = {};
  final List<Map<String,dynamic>> unoDeck = [];
  final List<Map<String,dynamic>> unoDiscard = [];
  String? unoCurrentId;
  String unoColor = 'أحمر';
  int unoDirection = 1;
  int unoPendingDraw = 0;
  final Set<String> unoCalled = {};
  final Set<String> unoNeedsCall = {};
  static String _token() => List.generate(18, (_) => 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'[Random.secure().nextInt(32)]).join();

  Future<String> start() async {
    server = await HttpServer.bind(InternetAddress.anyIPv4, 8765, shared: true);
    for (final i in List.generate(20, (i) => i + 1)) { tokens['slot$i'] = _token(); }
    tokens['host'] = _token();
    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
    String? ip;
    for (final n in interfaces) {
      for (final a in n.addresses) {
        if (!a.isLoopback && a.address != '0.0.0.0') { ip = a.address; break; }
      }
      if (ip != null) break;
    }
    ip ??= '192.168.43.1';
    server!.listen(_handle);
    return ip;
  }

  Future<void> _handle(HttpRequest r) async {
    r.response.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
    r.response.headers.set('Access-Control-Allow-Origin', '*');
    r.response.headers.set('Access-Control-Allow-Headers', 'Content-Type');
    r.response.headers.set('Access-Control-Allow-Methods', 'GET,POST,OPTIONS');
    if (r.method == 'OPTIONS') { r.response.statusCode=204; await r.response.close(); return; }
    if (r.method == 'GET' && (r.uri.path == '/web' || r.uri.path == '/')) {
      r.response.headers.set(HttpHeaders.contentTypeHeader, 'text/html; charset=utf-8');
      r.response.write(_webPlayerHtml); await r.response.close(); return;
    }
    Map<String,dynamic> body = {};
    if (r.method == 'POST') {
      try { body = jsonDecode(await utf8.decoder.bind(r).join()) as Map<String,dynamic>; } catch (_) {}
    }
    Map<String,dynamic> out = {'ok':false,'error':'طلب غير معروف'};
    final path = r.uri.path;
    if (path == '/host/participation' && r.method == 'POST' && body['key']==hostToken) {
      final wantsToPlay=body['join']==true;
      final name=(body['name']??'').toString().trim();
      final existing=players.where((p)=>p.id=='host').firstOrNull;
      if(phase!='lobby') out={'ok':false,'error':'مايمكنش تبدل مشاركة المسير من بعد ما تبدا اللعبة'};
      else if(wantsToPlay && name.isEmpty) out={'ok':false,'error':'دخل الاسم اللي غادي تلعب به'};
      else if(wantsToPlay && existing==null && players.length>=playerLimit) out={'ok':false,'error':'الغرفة عامرة. زيد عدد اللاعبين أو خلي المسير مراقباً'};
      else if(wantsToPlay) { if(existing==null) players.add(P('host',name,'')); else existing.name=name; out={'ok':true,'joined':true,'token':tokens['host']}; }
      else { players.removeWhere((p)=>p.id=='host'); out={'ok':true,'joined':false}; }
    } else if (path == '/join' && r.method == 'POST') {
      final slot = r.uri.queryParameters['slot'] ?? '';
      final name = (body['name'] ?? '').toString().trim();
      final token = tokens[slot];
      if (token == null || name.isEmpty) { out={'ok':false,'error':'بيانات الانضمام غير صحيحة'}; }
      else if (int.tryParse(slot.replaceFirst('slot','')) == null || int.parse(slot.replaceFirst('slot','')) > playerLimit) { out={'ok':false,'error':'الغرفة ممتلئة أو هذا المقعد غير متاح'}; }
      else if (players.any((p)=>p.id==slot)) { out={'ok':false,'error':'هذا المقعد محجوز بالفعل'}; }
      else if (phase != 'lobby') { out={'ok':false,'error':'اللعبة بدأت بالفعل'}; }
      else { players.add(P(slot,name,'')); out={'ok':true,'token':token,'name':name}; }
    } else if (path == '/web/join' && r.method == 'POST') {
      final name=(body['name']??'').toString().trim();
      final slotIndex=List.generate(playerLimit,(i)=>'slot${i+1}').firstWhere((id)=>!players.any((p)=>p.id==id),orElse:()=> '');
      if(name.isEmpty) out={'ok':false,'error':'دخل الاسم ديالك'};
      else if(phase!='lobby') out={'ok':false,'error':'اللعبة بدأت بالفعل'};
      else if(slotIndex.isEmpty) out={'ok':false,'error':'الغرفة عامرة'};
      else { players.add(P(slotIndex,name,'')); out={'ok':true,'token':tokens[slotIndex],'name':name}; }
    } else if (path == '/host/state' && r.uri.queryParameters['key']==hostToken) {
      out = {'ok':true,'phase':phase,'players':players.map((p)=>p.json()).toList(),
        'message':message,'lastDead':lastDead,'lastSaved':lastSaved,'winner':winner,'history':history,
        'mafia':mafiaCount,'doctor':doctorCount,'detective':detectiveCount,'playerLimit':playerLimit,'gameMode':gameMode,'drawRound':drawRound,'drawerId':drawerId,'drawMessage':drawMessage,'drawStrokes':drawStrokes,'scores':partyScores,'unoTop':unoDiscard.isEmpty?null:unoDiscard.last,'unoColor':unoColor,'unoCurrentId':unoCurrentId,'unoPendingDraw':unoPendingDraw,'unoCounts':unoHands.map((k,v)=>MapEntry(k,v.length))};
    } else if (path == '/player/state') {
      final p = _player(r.uri.queryParameters['key']);
      if (p != null) {
        out={'ok':true,'phase':phase,'player':{'id':p.id,'name':p.name,'role':p.role,'alive':p.alive},
          'message':message,'lastDead':lastDead,'winner':winner,'players':players.map((x)=>{'id':x.id,'name':x.name,'alive':x.alive}),
          'targets':players.where((x)=>x.alive && (x.id!=p.id || p.role=='طبيب')).map((x)=>{'id':x.id,'name':x.name}).toList(),
          'investigation':investigations[p.id],
          'investigationUsed':(actions[p.id]??'').startsWith('investigate:'),'gameMode':gameMode, ..._partyPlayerState(p)};
      }
    } else if (path == '/host/start' && r.method=='POST' && body['key']==hostToken) {
      gameMode=(body['gameMode']??gameMode).toString();
      playerLimit=(body['playerLimit'] as num?)?.toInt() ?? playerLimit;
      if (players.length != playerLimit) out={'ok':false,'error':'خاص يكون العدد المطلوب من اللاعبين متصلين'};
      else if (playerLimit<2 || playerLimit>20 || !['mafia','drawguess','uno'].contains(gameMode)) out={'ok':false,'error':'إعدادات اللعبة غير صالحة'};
      else if (gameMode=='mafia') {
        mafiaCount=(body['mafia'] as num?)?.toInt() ?? 1;
        doctorCount=(body['doctor'] as num?)?.toInt() ?? 1;
        detectiveCount=(body['detective'] as num?)?.toInt() ?? 1;
        if(playerLimit<3 || mafiaCount<1 || doctorCount<0 || detectiveCount<0 || mafiaCount+doctorCount+detectiveCount>playerLimit) out={'ok':false,'error':'توزيع الأدوار غير صالح'};
        else {
          final roles=<String>[...List.filled(mafiaCount,'مافيا'),...List.filled(doctorCount,'طبيب'),...List.filled(detectiveCount,'محقق')];
          roles.addAll(List.filled(playerLimit-roles.length,'مواطن'));
          roles.shuffle(Random.secure());
          for (var i=0;i<playerLimit;i++) { players[i].role=roles[i]; }
          phase='night'; message='حلّ الليل... كل لاعب ينفذ مهمته بسرية.'; actions.clear(); investigations.clear();
          out={'ok':true};
        }
      } else if(gameMode=='drawguess') { _startDrawGuess(); out={'ok':true}; }
      else { _startUno(); out={'ok':true}; }
    } else if (path == '/host/phase' && r.method=='POST' && body['key']==hostToken) {
      final cmd=body['command'];
      if (cmd=='endNight' && phase=='night') {
        final killVotes=actions.values.where((v)=>v.startsWith('kill:')).map((v)=>v.substring(5));
        final killCounts=<String,int>{}; for(final v in killVotes){killCounts[v]=(killCounts[v]??0)+1;}
        final maxKill=killCounts.values.isEmpty?0:killCounts.values.reduce(max);
        final killLeaders=killCounts.entries.where((e)=>e.value==maxKill).toList();
        final victim=killLeaders.length==1?killLeaders.first.key:null;
        final protected=actions.entries.where((e)=>e.value.startsWith('protect:')).map((e)=>e.value.substring(8)).toSet();
        lastDead=null; lastSaved=null;
        if (victim!=null && protected.contains(victim)) { lastSaved=players.where((p)=>p.id==victim).firstOrNull?.name; history.add('الليل: تمت حماية $lastSaved من القتل.'); }
        else if (victim!=null) {
          final dead=players.where((p)=>p.id==victim).firstOrNull;
          if (dead!=null && dead.alive) { dead.alive=false; lastDead=dead.name; history.add('الليل: تم إقصاء ${dead.name}.'); }
        }
        if(victim==null) history.add('الليل: لم يتم تسجيل هجوم ناجح.');
        actions.clear();
        _checkWinner();
        if (winner==null) { phase='day'; message=lastDead==null?'انتهى الليل، لم يتم إقصاء أي لاعب.': 'تم إقصاء $lastDead خلال الليل.'; }
        out={'ok':true};
      } else if (cmd=='endDay' && phase=='day') {
        final votes=actions.entries.where((e)=>e.value.startsWith('vote:')).map((e)=>e.value.substring(5)).toList();
        final counts=<String,int>{}; for(final v in votes){counts[v]=(counts[v]??0)+1;}
        final maxVotes=counts.values.isEmpty?0:counts.values.reduce(max);
        final winners=counts.entries.where((e)=>e.value==maxVotes).toList();
        lastDead=null;
        if (maxVotes>0 && winners.length==1) {
          final dead=players.where((p)=>p.id==winners.first.key).firstOrNull;
          if(dead!=null && dead.alive){dead.alive=false;lastDead=dead.name;history.add('النهار: صوّت اللاعبون لإقصاء ${dead.name}.');}
        }
        if(lastDead==null) history.add('النهار: تعادل أو لا توجد أصوات؛ لم يتم إقصاء أحد.');
        actions.clear(); investigations.clear(); _checkWinner();
        if(winner==null){phase='night';message=lastDead==null?'تعادل أو لا توجد أصوات. لم يتم إقصاء أحد.':'تم إقصاء $lastDead بالتصويت. حلّ الليل من جديد.';}
        out={'ok':true};
      } else {out={'ok':false,'error':'المرحلة الحالية لا تسمح بهذا الإجراء'};}
    } else if (path=='/player/game-action' && r.method=='POST') {
      final p=_player((body['key']??'').toString());
      final action=(body['action']??'').toString();
      if(p==null) out={'ok':false,'error':'جلسة اللاعب غير صالحة'};
      else if(gameMode=='drawguess' && phase=='playing') {
        if(action=='stroke' && p.id==drawerId) {
          final pts=body['points'];
          if(pts is List && pts.length>1 && pts.length<500) { drawStrokes.add({'points':pts,'color':(body['color']??'#ffffff').toString(),'width':(body['width'] as num?)?.toDouble()??4.0}); out={'ok':true}; }
          else out={'ok':false,'error':'الرسم غير صالح'};
        } else if(action=='clear' && p.id==drawerId) { drawStrokes.clear(); out={'ok':true}; }
        else if(action=='guess' && p.id!=drawerId && !correctGuessers.contains(p.id)) {
          final guess=(body['guess']??'').toString().trim();
          if(guess.isEmpty) out={'ok':false,'error':'كتب التخمين ديالك'};
          else if(_normalWord(guess)==_normalWord(secretWord)) { correctGuessers.add(p.id); partyScores[p.id]=(partyScores[p.id]??0)+2; if(correctGuessers.length==players.length-1) partyScores[drawerId!]=(partyScores[drawerId!]??0)+1; drawMessage='تخمين صحيح! ${p.name} عرف الكلمة.'; out={'ok':true,'correct':true,'message':'صحيح! ربحت نقطتين.'}; }
          else out={'ok':true,'correct':false,'message':'ماشي هي الكلمة، حاول مرة أخرى'};
        } else out={'ok':false,'error':'مايمكنش تنفيذ هاد الإجراء دابا'};
      } else if(gameMode=='uno' && phase=='playing') { out=_unoAction(p,action,body); }
      else out={'ok':false,'error':'اللعبة غير نشطة'};
    } else if (path=='/host/next-round' && r.method=='POST' && body['key']==hostToken && gameMode=='drawguess') {
      if(phase!='playing') out={'ok':false,'error':'الجولة غير نشطة'};
      else { _nextDrawRound(); out={'ok':true}; }
    } else if (path=='/player/action' && r.method=='POST') {
      final p=_player((body['key']??'').toString()); final action=(body['action']??'').toString(), target=(body['target']??'').toString();
      final t=players.where((x)=>x.id==target && x.alive).firstOrNull;
      if(p==null || !p.alive || t==null) out={'ok':false,'error':'الاختيار غير صالح'};
      else if(action=='kill' && phase=='night' && p.role=='مافيا'){
        actions[p.id]='kill:$target';out={'ok':true};
      } else if(action=='protect' && phase=='night' && p.role=='طبيب'){
        actions[p.id]='protect:$target';out={'ok':true};
      } else if(action=='investigate' && phase=='night' && p.role=='محقق' && !(actions[p.id]??'').startsWith('investigate:')){
        investigations[p.id]=t.role=='مافيا'?'نعم، هذا اللاعب من المافيا':'لا، هذا اللاعب ليس من المافيا';
        actions[p.id]='investigate:$target';out={'ok':true,'result':investigations[p.id]};
      } else if(action=='vote' && phase=='day'){
        actions[p.id]='vote:$target';out={'ok':true};
      } else if(action=='investigate' && phase=='night' && p.role=='محقق' && (actions[p.id]??'').startsWith('investigate:')){
        out={'ok':false,'error':'لقد استعملت التحقيق ديالك هاد الليلة. تقدر تحقق مع لاعب واحد فقط.'};
      } else out={'ok':false,'error':'لا يمكنك تنفيذ هذا الإجراء الآن'};
    }
    r.response.write(jsonEncode(out)); await r.response.close();
  }

  Map<String,dynamic> _partyPlayerState(P p) {
    if(gameMode=='drawguess') return {
      'drawRound':drawRound,'drawerId':drawerId,'isDrawer':p.id==drawerId,
      'secretWord':p.id==drawerId?secretWord:null,'drawStrokes':drawStrokes,
      'drawMessage':drawMessage,'correct':correctGuessers.contains(p.id),
      'correctCount':correctGuessers.length,'scores':partyScores,
      'guessedNames':players.where((x)=>correctGuessers.contains(x.id)).map((x)=>x.name).toList(),
    };
    if(gameMode=='uno') return {
      'unoHand':unoHands[p.id]??[],'unoTop':unoDiscard.isEmpty?null:unoDiscard.last,
      'unoColor':unoColor,'unoCurrentId':unoCurrentId,'unoDirection':unoDirection,
      'unoPendingDraw':unoPendingDraw,'unoCounts':unoHands.map((k,v)=>MapEntry(k,v.length)),
      'unoWinner':winner,'unoMyTurn':unoCurrentId==p.id,'unoCalled':unoCalled.contains(p.id),
    };
    return {};
  }
  String _normalWord(String s)=>s.toLowerCase().replaceAll(RegExp(r'[\sـًٌٍَُِّْ]'),'').replaceAll('أ','ا').replaceAll('إ','ا').replaceAll('آ','ا').replaceAll('ى','ي');
  void _startDrawGuess(){
    gameMode='drawguess'; phase='playing'; winner=null; drawRound=1; partyScores.clear();
    for(final p in players){partyScores[p.id]=0;}
    drawerId=players.first.id; _chooseWord(); drawMessage='ارسم الكلمة وخلي الآخرين يخمنوها.';
  }
  void _chooseWord(){ secretWord=wordBank[Random.secure().nextInt(wordBank.length)]; drawStrokes.clear(); correctGuessers.clear(); }
  void _nextDrawRound(){
    if(players.isEmpty)return;
    if(drawRound>=players.length){
      final best=partyScores.values.isEmpty?0:partyScores.values.reduce(max);
      final winners=players.where((p)=>(partyScores[p.id]??0)==best).map((p)=>p.name).toList();
      winner=winners.join(' و '); phase='ended'; drawMessage='انتهت جميع الجولات!'; return;
    }
    drawRound++; final idx=players.indexWhere((p)=>p.id==drawerId);
    drawerId=players[(idx+1)%players.length].id; _chooseWord(); drawMessage='دور رسام جديد!';
  }
  void _startUno(){
    gameMode='uno'; phase='playing'; winner=null; unoHands.clear(); unoDeck.clear(); unoDiscard.clear(); unoCalled.clear(); unoNeedsCall.clear(); unoPendingDraw=0; unoDirection=1;
    var n=0;
    const colors=['أحمر','أصفر','أخضر','أزرق'];
    for(final c in colors){
      unoDeck.add({'id':'u${n++}','color':c,'value':'0'});
      for(var v=1;v<=9;v++){for(var k=0;k<2;k++) unoDeck.add({'id':'u${n++}','color':c,'value':'$v'});}
      for(final v in ['تخطي','عكس','+2']){for(var k=0;k<2;k++)unoDeck.add({'id':'u${n++}','color':c,'value':v});}
    }
    for(var k=0;k<4;k++){unoDeck.add({'id':'u${n++}','color':'أسود','value':'تغيير'});unoDeck.add({'id':'u${n++}','color':'أسود','value':'+4'});}
    final secondDeck=<Map<String,dynamic>>[for(final c in unoDeck){...c,'id':'x${c['id']}'}];unoDeck.addAll(secondDeck);
    unoDeck.shuffle(Random.secure());
    for(final p in players){unoHands[p.id]=List.generate(7,(_)=>_takeUnoCard());}
    var top=_takeUnoCard(); while(top['color']=='أسود'){unoDeck.add(top);unoDeck.shuffle();top=_takeUnoCard();}
    unoDiscard.add(top); unoColor=top['color'] as String; unoCurrentId=players.first.id; message='بدأت لعبة UNO! الدور على ${players.first.name}.';
  }
  Map<String,dynamic> _takeUnoCard(){ if(unoDeck.isEmpty && unoDiscard.length>1){final top=unoDiscard.removeLast();unoDeck.addAll(unoDiscard);unoDiscard.clear();unoDiscard.add(top);unoDeck.shuffle();} if(unoDeck.isEmpty)return {'id':'empty${Random().nextInt(999999)}','color':'أسود','value':'تغيير'}; return unoDeck.removeLast(); }
  int _unoIndex(String? id)=>players.indexWhere((p)=>p.id==id);
  String? _unoNext(int from,{int steps=1}){if(players.isEmpty)return null;var i=from;for(var k=0;k<steps;k++){i=(i+unoDirection+players.length)%players.length;}return players[i].id;}
  void _unoAdvance({int steps=1}){final i=_unoIndex(unoCurrentId);unoCurrentId=_unoNext(i<0?0:i,steps:steps);}
  Map<String,dynamic> _unoAction(P p,String action,Map<String,dynamic> body){
    final hand=unoHands[p.id]??[];
    if(action=='callUno' && hand.length==1){unoCalled.add(p.id);unoNeedsCall.remove(p.id);return {'ok':true,'message':'UNO!'};}
    if(unoCurrentId!=p.id)return {'ok':false,'error':'مازال ما وصلش دورك'};
    for(final id in unoNeedsCall.toList()){if(!unoCalled.contains(id)){final missed=unoHands[id];if(missed!=null){missed.add(_takeUnoCard());missed.add(_takeUnoCard());}}unoNeedsCall.remove(id);}
    if(action=='draw'){
      final count=unoPendingDraw>0?unoPendingDraw:1;for(var i=0;i<count;i++){hand.add(_takeUnoCard());}unoPendingDraw=0;_unoAdvance();return {'ok':true,'message':'سحبتي $count ورقة'};
    }
    if(action=='play'){
      final id=(body['cardId']??'').toString();final card=hand.where((c)=>c['id']==id).firstOrNull;
      if(card==null)return {'ok':false,'error':'الورقة غير موجودة'};
      final color=card['color'].toString(),value=card['value'].toString();
      final canDrawStack=unoPendingDraw>0 && (value=='+2'||value=='+4');
      if(!canDrawStack && unoPendingDraw>0)return {'ok':false,'error':'خاصك تسحب الأوراق المطلوبة'};
      if(!canDrawStack && color!='أسود' && color!=unoColor && value!=unoDiscard.last['value'])return {'ok':false,'error':'اختار ورقة بنفس اللون أو الرقم'};
      hand.removeWhere((c)=>c['id']==id);unoDiscard.add(card);if(color!='أسود')unoColor=color;
      var steps=1;
      if(value=='تغيير'){unoColor=(body['chosenColor']??'أحمر').toString();}
      if(value=='+2')unoPendingDraw+=2;
      if(value=='+4'){unoPendingDraw+=4;unoColor=(body['chosenColor']??'أحمر').toString();}
      if(value=='تخطي')steps=2;
      if(value=='عكس'){unoDirection*=-1;steps=players.length==2?2:1;}
      if(hand.isEmpty){winner=p.name;phase='ended';message='فاز ${p.name} بلعبة UNO!';return {'ok':true,'message':'ربحتي اللعبة!'};}
      if(hand.length==1){unoCalled.remove(p.id);unoNeedsCall.add(p.id);}else{unoCalled.remove(p.id);unoNeedsCall.remove(p.id);}
      _unoAdvance(steps:steps);message='لعب ${p.name} ورقة $value.';return {'ok':true,'message':'تم لعب الورقة'};
    }
    return {'ok':false,'error':'إجراء غير معروف'};
  }

  P? _player(String? key) {
    if(key==null)return null;
    final id=tokens.entries.where((e)=>e.value==key).map((e)=>e.key).firstOrNull;
    if(id==null)return null;
    return players.where((p)=>p.id==id).firstOrNull;
  }
  void _checkWinner(){
    final alive=players.where((p)=>p.alive).toList();
    final mafia=alive.where((p)=>p.role=='مافيا').length;
    if(mafia==0){winner='المواطنون';phase='ended';message='انتصار المواطنين! تم كشف جميع أفراد المافيا.';}
    else if(mafia>=alive.length-mafia){winner='المافيا';phase='ended';message='انتصار المافيا!';}
  }
  void dispose(){server?.close(force:true);}
}


const String _webPlayerHtml = r'''<!doctype html><html lang="ar" dir="rtl"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="theme-color" content="#090d18"><title>Party Games</title><style>
*{box-sizing:border-box}body{margin:0;background:#090d18;color:#f5f6fa;font-family:Arial,sans-serif;padding:16px}.wrap{max-width:620px;margin:auto}.brand{text-align:center;color:#e7b85c;font-size:25px;font-weight:900;letter-spacing:2px;margin:10px}h2{color:#e7b85c;text-align:center;margin:8px 0 16px}.card{background:#151d2d;border:1px solid #ffffff18;border-radius:18px;padding:17px;margin:12px 0;box-shadow:0 10px 25px #0002}input,button{font:inherit;border-radius:12px;padding:13px;border:0}input{width:100%;background:#202b40;color:white;margin:6px 0}button{background:#e7b85c;color:#090d18;font-weight:bold;cursor:pointer;margin:5px 0}button:disabled{opacity:.4;cursor:not-allowed}.muted{color:#9aa6ba;text-align:center;font-size:13px}.hidden{display:none!important}.role{font-size:27px;color:#e7b85c;text-align:center;font-weight:bold}.row{display:flex;gap:8px}.row>*{flex:1}.canvasbox{background:#101827;border-radius:14px;overflow:hidden;border:1px solid #ffffff22}.canvasbox canvas{width:100%;height:330px;display:block;touch-action:none}.cardrow{display:flex;flex-wrap:wrap;gap:8px;justify-content:center}.unoCard{width:62px;height:92px;border:3px solid white;border-radius:12px;color:white;font-size:18px;font-weight:bold;box-shadow:0 4px 10px #0005}.unoCard:disabled{opacity:.55}.topcard{width:100px;height:145px;border:4px solid white;border-radius:18px;display:grid;place-items:center;color:white;font-size:27px;font-weight:900;margin:12px auto}.score{display:flex;justify-content:space-between;border-bottom:1px solid #ffffff18;padding:7px 0}
</style><div class="wrap"><div class="brand">PARTY GAMES</div><section id="join" class="card"><h2>الانضمام إلى الغرفة</h2><p class="muted">دخل الاسم ديالك باش تلعب مع أصحابك</p><input id="name" maxlength="24" placeholder="اسم اللاعب"><button style="width:100%" onclick="join()">دخول الغرفة</button><p id="joinErr" class="muted"></p></section><section id="game" class="hidden"><div class="card"><h2 id="playerName"></h2><div id="role" class="role"></div><p id="phase" class="muted"></p><p id="message" class="muted"></p></div><div id="waiting" class="card hidden"><h2>في انتظار المسير</h2><p class="muted">دخلتي للغرفة بنجاح. منين يبدأ المسير اللعبة، غادي تظهر ليك الواجهة ديالها هنا تلقائياً.</p></div>
<section id="mafia" class="hidden"><div class="card"><p id="alive" class="muted"></p><p id="result" class="muted"></p><div id="targets"></div><button id="mafiaAct" class="hidden" style="width:100%" onclick="actMafia()">تأكيد الاختيار</button></div></section>
<section id="draw" class="hidden"><div class="card"><h2 id="drawTitle">ارسم وخمّن</h2><p id="secret" class="role"></p><div class="canvasbox"><canvas id="board" width="900" height="600"></canvas></div><div class="row"><button id="clear" onclick="clearBoard()">مسح الرسم</button><button id="sendLine" class="hidden" onclick="sendLine()">إرسال الرسم</button></div><div id="guessBox" class="hidden"><input id="guess" placeholder="اكتب تخمينك"><button style="width:100%" onclick="guessWord()">إرسال التخمين</button></div><p id="drawFeedback" class="muted"></p><div id="scores"></div></div></section>
<section id="uno" class="hidden"><div class="card"><h2 id="unoTurn">UNO</h2><p id="unoInfo" class="muted"></p><div id="topCard" class="topcard">UNO</div><p class="muted">أوراقك</p><div id="hand" class="cardrow"></div><div class="row"><button id="drawCard" onclick="unoAction('draw')">سحب ورقة</button><button id="callUno" onclick="unoAction('callUno')">UNO!</button></div></div></section>
</section></div><script>
let key='',base=location.origin,selected='',drawing=false,line=[];const $=id=>document.getElementById(id);async function req(path,body){let r=await fetch(base+path,{method:body?'POST':'GET',headers:{'Content-Type':'application/json'},body:body?JSON.stringify(body):undefined});return r.json()}
async function join(){let n=$('name').value.trim();try{let r=await req('/web/join',{name:n});if(!r.ok){$('joinErr').textContent=r.error;return}key=r.token;$('join').classList.add('hidden');$('game').classList.remove('hidden');poll()}catch(e){$('joinErr').textContent='تعذر الاتصال بالمسير'}}
function show(id,on){$(id).classList.toggle('hidden',!on)}
async function poll(){if(!key)return;try{let s=await req('/player/state?key='+encodeURIComponent(key));if(s.ok&&s.player){let p=s.player;const active=s.phase!=='lobby';$('playerName').textContent=p.name;$('phase').textContent=({lobby:'في انتظار بدء اللعبة',night:'الليل',day:'النهار',playing:'اللعب مستمر',ended:'انتهت اللعبة'})[s.phase]||s.phase;$('message').textContent=s.message||'';$('role').textContent=active?(s.gameMode==='mafia'?(p.role||''):({drawguess:'ارسم وخمّن',uno:'UNO'})[s.gameMode]||''):'تم تسجيل دخولك بنجاح';show('waiting',!active);show('mafia',active&&s.gameMode==='mafia');show('draw',active&&s.gameMode==='drawguess');show('uno',active&&s.gameMode==='uno');if(active&&s.gameMode==='mafia')renderMafia(s);if(active&&s.gameMode==='drawguess')renderDraw(s);if(active&&s.gameMode==='uno')renderUno(s)}else if(s.error){$('joinErr').textContent=s.error}}catch(e){$('message').textContent='الاتصال بالمسير غير متاح حالياً. تأكد من نفس شبكة Wi-Fi.'}setTimeout(poll,900)}
function renderMafia(s){let p=s.player;$('alive').textContent=p.alive?'أنت على قيد اللعب':'تم إقصاؤك';$('result').textContent=s.investigation?'نتيجة التحقيق: '+s.investigation:(s.winner?'الفائز: '+s.winner:'');let role=p.role,needed=s.phase==='day'&&p.alive||s.phase==='night'&&p.alive&&['مافيا','طبيب','محقق'].includes(role)&&!(role==='محقق'&&s.investigationUsed);$('mafiaAct').classList.toggle('hidden',!needed);$('targets').innerHTML=needed?(s.targets||[]).map(t=>'<label style="display:block;padding:10px;border-bottom:1px solid #ffffff22"><input style="width:auto" type="radio" name="target" value="'+t.id+'" '+(selected===t.id?'checked':'')+' onchange="selected=this.value"> '+t.name+'</label>').join(''):''}
async function actMafia(){let t=selected||document.querySelector('input[name=target]:checked')?.value;if(!t)return;let s=await req('/player/state?key='+encodeURIComponent(key)),role=s.player.role,action=s.phase==='day'?'vote':({مافيا:'kill',طبيب:'protect',محقق:'investigate'})[role];let r=await req('/player/action',{key,action,target:t});$('result').textContent=r.result||r.error||'تم تسجيل اختيارك';selected=''}
const canvas=$('board'),ctx=canvas.getContext('2d');ctx.lineCap='round';ctx.lineJoin='round';function redraw(strokes){ctx.clearRect(0,0,canvas.width,canvas.height);ctx.strokeStyle='#fff';ctx.lineWidth=8;for(const s of strokes||[]){const pts=s.points||[];if(pts.length<2)continue;ctx.beginPath();ctx.moveTo(pts[0][0]*canvas.width,pts[0][1]*canvas.height);for(let i=1;i<pts.length;i++)ctx.lineTo(pts[i][0]*canvas.width,pts[i][1]*canvas.height);ctx.stroke()}}
canvas.addEventListener('pointerdown',e=>{if($('sendLine').classList.contains('hidden'))return;drawing=true;line=[];canvas.setPointerCapture(e.pointerId);addPoint(e)});canvas.addEventListener('pointermove',e=>{if(drawing)addPoint(e)});canvas.addEventListener('pointerup',()=>{drawing=false});function addPoint(e){const r=canvas.getBoundingClientRect();line.push([(e.clientX-r.left)/r.width,(e.clientY-r.top)/r.height]);ctx.lineTo(e.offsetX*canvas.width/r.width,e.offsetY*canvas.height/r.height);if(line.length===1)ctx.moveTo(e.offsetX*canvas.width/r.width,e.offsetY*canvas.height/r.height);ctx.strokeStyle='#fff';ctx.lineWidth=8;ctx.stroke()}
async function sendLine(){if(line.length>1){await req('/player/game-action',{key,action:'stroke',points:line,color:'#ffffff',width:8});line=[]}}
async function clearBoard(){await req('/player/game-action',{key,action:'clear'});redraw([])}async function guessWord(){let v=$('guess').value.trim();if(!v)return;let r=await req('/player/game-action',{key,action:'guess',guess:v});$('drawFeedback').textContent=r.message||r.error||'';$('guess').value=''}
function renderDraw(s){$('drawTitle').textContent='الجولة '+s.drawRound+' • '+(s.isDrawer?'دورك في الرسم':'حاول تخمين الكلمة');$('secret').textContent=s.isDrawer?'الكلمة: '+(s.secretWord||''):'خمن الرسم';show('sendLine',s.isDrawer);show('clear',s.isDrawer);show('guessBox',!s.isDrawer&&!s.correct);$('drawFeedback').textContent=s.correct?'أحسنت! عرفت الكلمة.':(s.drawMessage||'');redraw(s.drawStrokes);$('scores').innerHTML=Object.entries(s.scores||{}).map(([id,n])=>'<div class="score"><span>'+((s.players||[]).find(p=>p.id===id)?.name||id)+'</span><b>'+n+' نقاط</b></div>').join('')}
function color(c){return ({'أحمر':'#e34b4b','أصفر':'#f0c94d','أخضر':'#37b879','أزرق':'#3478d4','أسود':'#252a36'})[c]||'#555'}
function renderUno(s){window.lastUnoHand=s.unoHand||[];$('unoTurn').textContent=s.unoMyTurn?'دورك الآن':'انتظر دورك';const who=(s.players||[]).find(p=>p.id===s.unoCurrentId)?.name||'';$('unoInfo').textContent='الدور على: '+who+' • اللون الحالي: '+s.unoColor+' • '+(s.unoPendingDraw||0)+' أوراق للسحب';let top=s.unoTop;$('topCard').style.background=color(top?.color);$('topCard').textContent=top?.value||'UNO';$('hand').innerHTML=(s.unoHand||[]).map(c=>'<button class="unoCard" style="background:'+color(c.color)+'" '+(!s.unoMyTurn?'disabled':'')+' onclick="playCard(\''+c.id+'\')">'+c.value+'</button>').join('');$('drawCard').disabled=!s.unoMyTurn;$('drawCard').textContent=s.unoPendingDraw>0?'سحب '+s.unoPendingDraw+' أوراق':'سحب ورقة';$('callUno').disabled=(s.unoHand||[]).length!==1}
async function playCard(id){const c=(window.lastUnoHand||[]).find(x=>x.id===id);let chosen='أحمر';if(c&&c.color==='أسود'){chosen=prompt('اختار اللون: أحمر أو أصفر أو أخضر أو أزرق','أحمر')||'أحمر';if(!['أحمر','أصفر','أخضر','أزرق'].includes(chosen)){alert('اللون غير صالح');return}}let r=await req('/player/game-action',{key,action:'play',cardId:id,chosenColor:chosen});if(!r.ok)alert(r.error)}async function unoAction(action){let r=await req('/player/game-action',{key,action});if(!r.ok)alert(r.error)}
</script></html>''';

class HomePage extends StatelessWidget {
  const HomePage({super.key});
  @override Widget build(BuildContext context)=>Scaffold(body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:620),child:ListView(padding:const EdgeInsets.all(20),children:[
    Container(height:155,decoration:BoxDecoration(borderRadius:BorderRadius.circular(24),gradient:const LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:[Color(0xFF25334A),Color(0xFF111827),Color(0xFF342A20)]),border:Border.all(color:gold.withOpacity(.28))),child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[const Icon(Icons.celebration_rounded,color:gold,size:38),const SizedBox(height:8),const Text('PARTY GAMES',style:TextStyle(fontSize:27,fontWeight:FontWeight.w900,letterSpacing:2,color:gold)),const SizedBox(height:5),const Text('اختار لعبتك واجمع أصحابك',style:TextStyle(color:Colors.white70))])),
    const SizedBox(height:22),
    const SizedBox(height:22),
    _gameTile(context,'ليلة المافيا','الخداع والتحقيق والأدوار السرية',Icons.groups,gold),
    const SizedBox(height:12),_gameTile(context,'ارسم وخمّن','ارسم الكلمة وخلي أصحابك يخمنوها',Icons.brush,const Color(0xFF55C9B5)),
    const SizedBox(height:12),_gameTile(context,'UNO','أوراق ملونة ومنافسة جماعية',Icons.style,const Color(0xFFF0C94D)),
    const SizedBox(height:22),
    _bigButton(context,'إنشاء غرفة جديدة',Icons.admin_panel_settings,()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const HostPage()))),
    const SizedBox(height:12),_bigButton(context,'الانضمام إلى غرفة',Icons.qr_code_scanner,()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const PlayerJoinPage()))),
    const SizedBox(height:18),const Text('هاتف واحد للمسير • اللاعبون عبر التطبيق أو QR والمتصفح',textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:11))
  ])))));
}
Widget _gameTile(BuildContext c,String title,String subtitle,IconData icon,Color color)=>Container(padding:const EdgeInsets.all(16),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(18),border:Border.all(color:color.withOpacity(.28))),child:Row(children:[Container(width:48,height:48,decoration:BoxDecoration(color:color.withOpacity(.13),borderRadius:BorderRadius.circular(14)),child:Icon(icon,color:color,size:26)),const SizedBox(width:14),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(title,style:const TextStyle(fontSize:17,fontWeight:FontWeight.bold)),const SizedBox(height:3),Text(subtitle,style:const TextStyle(color:muted,fontSize:12))]))]));
Widget _bigButton(BuildContext c,String t,IconData i,VoidCallback f)=>SizedBox(width:double.infinity,height:58,child:FilledButton.icon(onPressed:f,icon:Icon(i),label:Text(t,style:const TextStyle(fontSize:17,fontWeight:FontWeight.bold)),style:FilledButton.styleFrom(backgroundColor:panel,foregroundColor:gold,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16),side:const BorderSide(color:gold,width:.6)))));
Widget titleText(String s)=>Text(s,style:const TextStyle(fontSize:21,fontWeight:FontWeight.bold));
Widget card(Widget child)=>Container(width:double.infinity,padding:const EdgeInsets.all(16),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(18),border:Border.all(color:Colors.white10)),child:child);
Future<Map<String,dynamic>> post(String url,Map<String,dynamic> body) async {
  final r=await http.post(Uri.parse(url),headers:{'Content-Type':'application/json'},body:jsonEncode(body)).timeout(const Duration(seconds:5));
  return jsonDecode(r.body) as Map<String,dynamic>;
}

class HostPage extends StatefulWidget {const HostPage({super.key});@override State<HostPage> createState()=>_HostPageState();}
class _HostPageState extends State<HostPage>{
  final g=GameServer(); String? ip; String error=''; Timer? timer; Map<String,dynamic> state={}; bool starting=false; bool hostJoins=false; bool hostJoinBusy=false; final hostName=TextEditingController(text:'المسير');
  int mafia=1,doctor=1,detective=1,playerLimit=6; String gameMode='mafia';
  @override void initState(){super.initState();_start();}
  Future<void> _start() async {try{final a=await g.start();if(!mounted)return;setState(()=>ip=a);_fetchState();_startPolling();}catch(e){setState(()=>error='تعذر تشغيل الغرفة: $e');}}
  Future<void> _fetchState() async {try{final r=await http.get(Uri.parse('http://$ip:8765/host/state?key=${g.hostToken}')).timeout(const Duration(seconds:4));if(mounted&&r.statusCode==200)setState(()=>state=jsonDecode(r.body));}catch(_){ } }
  void _startPolling(){timer?.cancel();timer=Timer.periodic(const Duration(seconds:2),(_)=>_fetchState());}
  Future<void> _setHostParticipation(bool join) async { if(ip==null)return; setState(()=>hostJoinBusy=true); try { final r=await post('http://$ip:8765/host/participation',{'key':g.hostToken,'join':join,'name':hostName.text.trim()}); if(!r['ok']) { setState(()=>error=r['error']??'تعذر تحديث مشاركة المسير'); } else { setState(()=>hostJoins=join); await _fetchState(); } } catch(e) { setState(()=>error='تعذر تحديث مشاركة المسير'); } finally { if(mounted)setState(()=>hostJoinBusy=false); } }
  Future<void> _startGame() async {setState(()=>starting=true);try{if(hostJoins){final sync=await post('http://$ip:8765/host/participation',{'key':g.hostToken,'join':true,'name':hostName.text.trim()});if(!sync['ok']){setState(()=>error=sync['error']??'تعذر تحديث اسم المسير');return;}}final r=await post('http://$ip:8765/host/start',{'key':g.hostToken,'mafia':mafia,'doctor':doctor,'detective':detective,'playerLimit':playerLimit,'gameMode':gameMode});if(!r['ok'])setState(()=>error=r['error']);}catch(e){setState(()=>error='خطأ في بدء اللعبة: $e');}finally{if(mounted)setState(()=>starting=false);}}
  Future<void> _phase(String cmd) async {try{final r=await post('http://$ip:8765/host/phase',{'key':g.hostToken,'command':cmd});if(!r['ok'])setState(()=>error=r['error']);}catch(e){setState(()=>error='تعذر تنفيذ الأمر: $e');}}
  Future<void> _nextRound() async {try{final r=await post('http://$ip:8765/host/next-round',{'key':g.hostToken});if(!r['ok'])setState(()=>error=r['error']);}catch(e){setState(()=>error='تعذر الانتقال للجولة التالية');}}
  @override void dispose(){timer?.cancel();hostName.dispose();g.dispose();super.dispose();}
  @override Widget build(BuildContext context){
    final ps=(state['players'] as List? ?? []).cast<Map>();
    final phase=(state['phase']??'lobby').toString();
    return Scaffold(appBar:AppBar(title:const Text('غرفة المسير'),actions:[IconButton(onPressed:()=>setState(()=>error=''),icon:const Icon(Icons.refresh))]),body:SafeArea(child:ListView(padding:const EdgeInsets.all(16),children:[
      card(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('لوحة التحكم',style:TextStyle(color:gold,fontWeight:FontWeight.bold)),const SizedBox(height:8),Text('الحالة: ${_phaseName(phase)}'),Text('اللاعبون: ${ps.length}/$playerLimit'),if(ip!=null)Text('عنوان الاتصال: $ip:8765',style:const TextStyle(color:muted,fontSize:12))])),
      const SizedBox(height:14),
      if(phase=='lobby') ...[
        titleText('مشاركة المسير'),
        card(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          SwitchListTile(contentPadding:EdgeInsets.zero,activeColor:gold,title:const Text('بغيت نشارك فاللعب'),subtitle:const Text('إلا فعلتيها، المسير غادي يتحسب كلاعب ضمن العدد المحدد.',style:TextStyle(color:muted,fontSize:12)),value:hostJoins,onChanged:hostJoinBusy?null:_setHostParticipation),
          if(hostJoins) TextField(controller:hostName,decoration:const InputDecoration(labelText:'اسم المسير'),onSubmitted:(_)=>_setHostParticipation(true)),
          if(hostJoins) const Text('تقدر تفتح واجهة اللعب ديالك من بعد بدء الجولة، وترجع للوحة المسير وقت ما بغيتي.',style:TextStyle(color:muted,fontSize:12)),
        ])),
        titleText('اختيار اللعبة'),
        card(DropdownButton<String>(isExpanded:true,value:gameMode,items:const [DropdownMenuItem(value:'mafia',child:Text('ليلة المافيا')),DropdownMenuItem(value:'drawguess',child:Text('ارسم وخمّن')),DropdownMenuItem(value:'uno',child:Text('UNO'))],onChanged:ps.isNotEmpty?null:(v){final next=v??'mafia';setState(()=>gameMode=next);if(next=='mafia'&&playerLimit<3){setState(()=>playerLimit=3);g.playerLimit=3;}})),
        const SizedBox(height:12),titleText('عدد اللاعبين'),
        card(Row(children:[const Expanded(child:Text('عدد المقاعد')),DropdownButton<int>(value:playerLimit,items:List.generate(gameMode=='mafia'?18:19,(i)=>i+(gameMode=='mafia'?3:2)).map((n)=>DropdownMenuItem(value:n,child:Text('$n لاعبين'))).toList(),onChanged:ps.isNotEmpty?null:(v){final n=v??(gameMode=='mafia'?3:2);setState(()=>playerLimit=n);g.playerLimit=n;})])),
        const SizedBox(height:10),
        card(Column(children:[const Text('رمز موحّد للانضمام',style:TextStyle(color:gold,fontWeight:FontWeight.bold)),const SizedBox(height:6),const Text('اللي عندو التطبيق يمسحو من داخل التطبيق، والآخر يمسحو بكاميرا الهاتف ويفتح المتصفح.',textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:12)),const SizedBox(height:12),if(ip!=null)QrImageView(data:'http://$ip:8765/web',size:205,backgroundColor:Colors.white),if(ip!=null)SelectableText('http://$ip:8765/web',style:const TextStyle(color:muted,fontSize:11))])),
        titleText('اللاعبون المتصلون (${ps.length}/$playerLimit)'),const SizedBox(height:8),
        if(ps.isEmpty)card(const Text('مازال ما دخل حتى لاعب. شارك رمز QR مع أصحابك.',textAlign:TextAlign.center,style:TextStyle(color:muted)))
        else ...ps.map((p)=>card(Row(children:[const Icon(Icons.person,color:gold),const SizedBox(width:10),Expanded(child:Text('${(p['name']??'').toString()}${p['id']=='host'?' (المسير)':''}')),const Icon(Icons.check_circle,color:Colors.green)]))),
        if(gameMode=='mafia') ...[const SizedBox(height:14),titleText('توزيع الأدوار'),const SizedBox(height:8),
        _counter('المافيا',mafia,(v)=>setState(()=>mafia=v),min:1,max:playerLimit),
        _counter('الطبيب',doctor,(v)=>setState(()=>doctor=v),min:0,max:playerLimit),
        _counter('المحقق',detective,(v)=>setState(()=>detective=v),min:0,max:playerLimit),
        Text('المواطنون: ${max(0,playerLimit-mafia-doctor-detective)}',style:const TextStyle(color:muted)),],
        const SizedBox(height:12),FilledButton.icon(onPressed:ps.length==playerLimit&&!starting? _startGame:null,icon:const Icon(Icons.play_arrow),label:Text(starting?'جارٍ البدء...':'بدء اللعبة'),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg)),
      ] else ...[
        if(hostJoins) FilledButton.icon(onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>PlayerPage(base:'http://$ip:8765',keyToken:g.tokens['host']!))),icon:const Icon(Icons.sports_esports),label:const Text('الدخول إلى واجهة اللعب ديالي')),
        card(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[titleText(gameMode=='mafia'?'ليلة المافيا':gameMode=='drawguess'?'ارسم وخمّن':'UNO'),const SizedBox(height:6),Text((state['message']??'').toString()),if(state['winner']!=null)Text('الفائز: ${state['winner']}',style:const TextStyle(color:gold,fontSize:20,fontWeight:FontWeight.bold)),if(gameMode=='drawguess')Text('الجولة: ${state['drawRound']??1} / $playerLimit',style:const TextStyle(color:muted)),if(gameMode=='uno'&&state['unoTop']!=null)Text('اللون الحالي: ${state['unoColor']??''} • الدور: ${ps.where((p)=>p['id']==state['unoCurrentId']).map((p)=>p['name']).firstOrNull??''}',style:const TextStyle(color:gold))])),
        const SizedBox(height:12),titleText('اللاعبون'),const SizedBox(height:8),
        ...ps.map((p)=>card(Row(children:[const Icon(Icons.person,color:gold),const SizedBox(width:10),Expanded(child:Text('${p['name']}${p['id']=='host'?' (المسير)':''}')),if(gameMode=='drawguess')Text('${(state['scores'] as Map? ?? {})[p['id']]??0} نقطة',style:const TextStyle(color:gold)),if(gameMode=='uno')Text('${(state['unoCounts'] as Map? ?? {})[p['id']]??0} أوراق',style:const TextStyle(color:muted)),if(gameMode=='mafia')Text('${p['alive']==true?'حي':'مقصى'} • ${p['role']}',style:const TextStyle(color:muted))]))),
        if(gameMode=='drawguess'&&phase=='playing')FilledButton.icon(onPressed:_nextRound,icon:const Icon(Icons.skip_next),label:const Text('إنهاء الجولة والانتقال للرسام التالي')),
        if(gameMode=='mafia') ...[const SizedBox(height:14),titleText('سجل النتائج'),const SizedBox(height:8),...((state['history'] as List? ?? []).map((entry)=>card(Text(entry.toString(),style:const TextStyle(color:muted))))),const SizedBox(height:12),if(phase=='night')FilledButton(onPressed:()=>_phase('endNight'),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg),child:const Text('إنهاء الليل وإعلان النتيجة')),if(phase=='day')FilledButton(onPressed:()=>_phase('endDay'),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg),child:const Text('إنهاء التصويت وبدء الليل'))],
        if(phase=='ended')FilledButton(onPressed:()=>Navigator.pop(context),child:const Text('إنهاء الجلسة')),
      ],
      if(error.isNotEmpty)Padding(padding:const EdgeInsets.only(top:12),child:Text(error,style:const TextStyle(color:Colors.redAccent))),
      const SizedBox(height:20),const Text('ملاحظة: فعّل نقطة الاتصال في هاتف المسير قبل بدء الغرفة، واتصل بها من بقية الهواتف.',style:TextStyle(color:muted,fontSize:12))
    ])));
  }
  Widget _counter(String label,int value,ValueChanged<int> change,{int min=0,int max=6})=>card(Row(children:[Expanded(child:Text(label)),IconButton(onPressed:value>min?()=>change(value-1):null,icon:const Icon(Icons.remove_circle_outline)),Text('$value',style:const TextStyle(fontSize:18)),IconButton(onPressed:value<max&&mafia+doctor+detective<playerLimit?()=>change(value+1):null,icon:const Icon(Icons.add_circle_outline))]));
  String _phaseName(String p)=>{'lobby':'الردهة','night':'الليل','day':'النهار','ended':'انتهت اللعبة'}[p]??p;
}

class PlayerJoinPage extends StatefulWidget {const PlayerJoinPage({super.key});@override State<PlayerJoinPage> createState()=>_PlayerJoinPageState();}
class _PlayerJoinPageState extends State<PlayerJoinPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('الانضمام إلى اللعبة')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.qr_code_scanner, size: 72, color: gold),
              const SizedBox(height: 16),
              titleText('امسح رمز المسير'),
              const SizedBox(height: 8),
              const Text(
                'اتصل بنقطة اتصال هاتف المسير، ثم امسح رمز QR الموحد.',
                textAlign: TextAlign.center,
                style: TextStyle(color: muted),
              ),
              const SizedBox(height: 22),
              FilledButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => ScannerPage()),
                ),
                icon: const Icon(Icons.camera_alt),
                label: const Text('فتح الكاميرا ومسح QR'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ScannerPage extends StatefulWidget {const ScannerPage({super.key});@override State<ScannerPage> createState()=>_ScannerPageState();}
class _ScannerPageState extends State<ScannerPage>{
  bool handled=false;
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('مسح رمز اللاعب')),body:MobileScanner(onDetect:(capture){
    if(handled)return;
    final raw=capture.barcodes.firstOrNull?.rawValue;if(raw==null)return;
    final uri=Uri.tryParse(raw);if(uri==null)return;
    final base='${uri.scheme}://${uri.host}:${uri.port}';
    if(uri.path=='/web'||uri.path=='/'||uri.queryParameters['slot']!=null){handled=true;Navigator.pushReplacement(context,MaterialPageRoute(builder:(_)=>PlayerNamePage(base:base,slot:uri.queryParameters['slot']??'auto')));}
  }));
}

class PlayerNamePage extends StatefulWidget {final String base,slot;const PlayerNamePage({super.key,required this.base,required this.slot});@override State<PlayerNamePage> createState()=>_PlayerNamePageState();}
class _PlayerNamePageState extends State<PlayerNamePage>{
  final name=TextEditingController();String error='';bool busy=false;
  @override void dispose(){name.dispose();super.dispose();}
  Future<void> join() async {setState(()=>busy=true);try{final r=widget.slot=='auto'?await post('${widget.base}/web/join',{'name':name.text}):await post('${widget.base}/join?slot=${widget.slot}',{'name':name.text});if(r['ok']&&mounted)Navigator.pushReplacement(context,MaterialPageRoute(builder:(_)=>PlayerPage(base:widget.base,keyToken:r['token'])));else setState(()=>error=r['error']??'تعذر الانضمام');}catch(e){setState(()=>error='تعذر الاتصال بالمسير. تأكد من الشبكة.');}finally{if(mounted)setState(()=>busy=false);}}
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('تأكيد الانضمام')),body:Padding(padding:const EdgeInsets.all(22),child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
    titleText('شنو الاسم ديالك؟'),const SizedBox(height:18),TextField(controller:name,onChanged:(_)=>setState((){}),decoration:const InputDecoration(labelText:'اسم اللاعب'),textAlign:TextAlign.center),
    const SizedBox(height:16),SizedBox(width:double.infinity,child:FilledButton(onPressed:busy||name.text.trim().isEmpty?null:join,child:Text(busy?'جارٍ الاتصال...':'دخول الغرفة'))),
    if(error.isNotEmpty)Text(error,style:const TextStyle(color:Colors.redAccent))
  ])));
}

class DrawBoardPainter extends CustomPainter {
  final List<Map> strokes; final List<Offset> live;
  DrawBoardPainter(this.strokes,this.live);
  @override void paint(Canvas canvas,Size size){
    for(final stroke in strokes){final pts=(stroke['points'] as List? ?? []).cast<List>();if(pts.length<2)continue;final paint=Paint()..color=Colors.white..strokeWidth=((stroke['width'] as num?)?.toDouble()??4)..strokeCap=StrokeCap.round..style=PaintingStyle.stroke;for(var i=1;i<pts.length;i++){final a=pts[i-1],b=pts[i];canvas.drawLine(Offset((a[0] as num).toDouble()*size.width,(a[1] as num).toDouble()*size.height),Offset((b[0] as num).toDouble()*size.width,(b[1] as num).toDouble()*size.height),paint);}}
    final p=Paint()..color=gold..strokeWidth=4..strokeCap=StrokeCap.round;for(var i=1;i<live.length;i++){canvas.drawLine(Offset(live[i-1].dx*size.width,live[i-1].dy*size.height),Offset(live[i].dx*size.width,live[i].dy*size.height),p);}
  }
  @override bool shouldRepaint(covariant DrawBoardPainter old)=>true;
}

class PlayerPage extends StatefulWidget {final String base,keyToken;const PlayerPage({super.key,required this.base,required this.keyToken});@override State<PlayerPage> createState()=>_PlayerPageState();}
class _PlayerPageState extends State<PlayerPage>{
  Timer? timer;Map<String,dynamic> state={};String error='',selected='';bool busy=false;
  final TextEditingController guessController=TextEditingController();
  List<Offset> liveLine=[];
  @override void initState(){super.initState();_poll();timer=Timer.periodic(const Duration(seconds:2),(_)=>_poll());}
  Future<void> _poll() async {try{final r=await http.get(Uri.parse('${widget.base}/player/state?key=${widget.keyToken}')).timeout(const Duration(seconds:4));if(mounted&&r.statusCode==200)setState(()=>state=jsonDecode(r.body));}catch(_){if(mounted)setState(()=>error='الاتصال بالمسير منقطع. حاول الرجوع إلى الشبكة.');}}
  Future<void> _act(String action) async {setState(()=>busy=true);try{final r=await post('${widget.base}/player/action',{'key':widget.keyToken,'action':action,'target':selected});if(!r['ok'])setState(()=>error=r['error']??'تعذر تنفيذ الاختيار');else setState(()=>error=r['result']??'تم تسجيل اختيارك بسرية.');}catch(_){setState(()=>error='تعذر إرسال الاختيار');}finally{if(mounted)setState(()=>busy=false);}}
  @override void dispose(){timer?.cancel();guessController.dispose();super.dispose();}
  @override Widget build(BuildContext context){
    if(state['gameMode']=='drawguess') return _buildDrawGuess();
    if(state['gameMode']=='uno') return _buildUno();
    final p=(state['player'] as Map?)?.cast<String,dynamic>()??{};
    final role=(p['role']??'').toString(),phase=(state['phase']??'lobby').toString();
    final targets=(state['targets'] as List? ?? []).cast<Map>();
    final alive=p['alive']==true;
    return Scaffold(backgroundColor:phase=='day'?const Color(0xFF211D25):bg,appBar:AppBar(title:const Text('مساحة اللاعب'),automaticallyImplyLeading:false,backgroundColor:phase=='day'?const Color(0xFF211D25):bg),body:SafeArea(child:ListView(padding:const EdgeInsets.all(18),children:[
      if(p.isEmpty)card(const Center(child:Padding(padding:EdgeInsets.all(22),child:CircularProgressIndicator(color:gold))))
      else ...[
        card(Column(children:[Text((p['name']??'').toString(),style:const TextStyle(color:muted)),const SizedBox(height:12),
          Icon(_roleIcon(role),size:48,color:gold),const SizedBox(height:8),
          Text(role.isEmpty?'في انتظار توزيع الأدوار':role,style:const TextStyle(fontSize:27,fontWeight:FontWeight.bold,color:gold)),
          const SizedBox(height:6),Text(alive?'أنت على قيد اللعب':'تم إقصاؤك',style:TextStyle(color:alive?Colors.green:muted))
        ])),
        const SizedBox(height:14),card(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Row(children:[Icon(phase=='day'?Icons.wb_sunny_rounded:Icons.nights_stay_rounded,color:phase=='day'?gold:Colors.indigoAccent),const SizedBox(width:8),Expanded(child:titleText(_phaseName(phase)))]),const SizedBox(height:8),Text((state['message']??'').toString()),if(state['winner']!=null)Text('الفائز: ${state['winner']}',style:const TextStyle(color:gold,fontSize:22))])),
        if(state['investigation']!=null)Padding(padding:const EdgeInsets.only(top:12),child:card(Text('نتيجة التحقيق: ${state['investigation']}',style:const TextStyle(color:gold,fontSize:17)))),
        if(alive && phase=='night' && role=='محقق' && state['investigationUsed']==true)
          card(const Text('استعملت التحقيق ديالك هاد الليلة. تقدر تحقق مع لاعب واحد فقط، وانتظر حتى الليلة القادمة.',style:TextStyle(color:gold))),
        if(alive && phase=='night' && ['مافيا','طبيب','محقق'].contains(role) && !(role=='محقق' && state['investigationUsed']==true)) ...[
          const SizedBox(height:18),titleText(_actionTitle(role)),const SizedBox(height:10),
          ...targets.map((t)=>RadioListTile<String>(value:t['id'],groupValue:selected,activeColor:gold,title:Text(t['name']),onChanged:(v)=>setState(()=>selected=v??''))),
          FilledButton(onPressed:selected.isEmpty||busy?null:()=>_act({'مافيا':'kill','طبيب':'protect','محقق':'investigate'}[role]!),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg),child:Text(busy?'جارٍ الإرسال...':'تأكيد الاختيار'))
        ],
        if(alive && phase=='day') ...[
          const SizedBox(height:18),titleText('التصويت لإقصاء لاعب'),const SizedBox(height:8),
          ...targets.map((t)=>RadioListTile<String>(value:t['id'],groupValue:selected,activeColor:gold,title:Text(t['name']),onChanged:(v)=>setState(()=>selected=v??''))),
          FilledButton(onPressed:selected.isEmpty||busy?null:()=>_act('vote'),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg),child:const Text('تأكيد التصويت'))
        ],
        if(!alive)const Padding(padding:EdgeInsets.all(18),child:Text('أنت متفرج الآن. يمكنك متابعة مجريات اللعبة دون التصويت أو تنفيذ المهام.',textAlign:TextAlign.center,style:TextStyle(color:muted))),
      ],
      if(error.isNotEmpty)Padding(padding:const EdgeInsets.only(top:12),child:Text(error,style:const TextStyle(color:gold))),
    ])));
  }
  Future<void> _gameAction(String action,{Map<String,dynamic> extra=const {}}) async {setState(()=>busy=true);try{final r=await post('${widget.base}/player/game-action',{'key':widget.keyToken,'action':action,...extra});if(!r['ok'])setState(()=>error=r['error']??'تعذر تنفيذ الإجراء');else setState(()=>error=r['message']??'');}catch(_){setState(()=>error='تعذر الاتصال بالغرفة');}finally{if(mounted)setState(()=>busy=false);}}
  Widget _buildDrawGuess(){
    final player=(state['player'] as Map?)?.cast<String,dynamic>()??{};
    final isDrawer=state['isDrawer']==true;final strokes=(state['drawStrokes'] as List? ?? []).cast<Map>();final scores=(state['scores'] as Map? ?? {});
    return Scaffold(appBar:AppBar(title:const Text('ارسم وخمّن')),body:SafeArea(child:ListView(padding:const EdgeInsets.all(14),children:[
      card(Column(children:[Text((player['name']??'').toString(),style:const TextStyle(color:muted)),Text('الجولة ${state['drawRound']??1}',style:const TextStyle(color:gold,fontSize:22,fontWeight:FontWeight.bold)),Text(isDrawer?'أنت الرسام':'خمن الرسم',style:const TextStyle(fontSize:18))])),
      const SizedBox(height:12),if(isDrawer)card(Column(children:[const Text('ارسم هذه الكلمة دون أن تكشفها',style:TextStyle(color:muted)),Text((state['secretWord']??'').toString(),style:const TextStyle(color:gold,fontSize:27,fontWeight:FontWeight.bold))]))
      else card(Text(state['correct']==true?'أحسنت! لقد عرفت الكلمة.':(state['drawMessage']??'شوف الرسم وخمن الكلمة.'),textAlign:TextAlign.center)),
      const SizedBox(height:12),Container(height:330,decoration:BoxDecoration(color:const Color(0xFF101827),borderRadius:BorderRadius.circular(18),border:Border.all(color:Colors.white12)),child:GestureDetector(onPanStart:isDrawer?(_){liveLine=[];}:null,onPanUpdate:isDrawer?(d){final pt=d.localPosition;liveLine.add(Offset((pt.dx/(MediaQuery.of(context).size.width-28)).clamp(0.0,1.0).toDouble(),(pt.dy/330).clamp(0.0,1.0).toDouble()));setState((){});}:null,onPanEnd:isDrawer?(_){final points=liveLine.map((o)=>[o.dx.clamp(0.0,1.0),o.dy.clamp(0.0,1.0)]).toList();if(points.length>1)_gameAction('stroke',extra:{'points':points,'color':'#FFFFFF','width':4});setState(()=>liveLine=[]);}:null,child:CustomPaint(painter:DrawBoardPainter(strokes,liveLine),child:const SizedBox.expand()))),
      if(isDrawer)Row(children:[Expanded(child:OutlinedButton.icon(onPressed:()=>_gameAction('clear'),icon:const Icon(Icons.delete_outline),label:const Text('مسح الرسم'))),const SizedBox(width:8),Expanded(child:OutlinedButton.icon(onPressed:()=>_gameAction('clear'),icon:const Icon(Icons.refresh),label:const Text('إعادة')))])
      else if(state['correct']!=true)Row(children:[Expanded(child:TextField(controller:guessController,decoration:const InputDecoration(hintText:'اكتب تخمينك'))),const SizedBox(width:8),FilledButton(onPressed:busy?null:(){_gameAction('guess',extra:{'guess':guessController.text});guessController.clear();},child:const Text('إرسال'))]),
      const SizedBox(height:10),card(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('النقاط',style:TextStyle(color:gold,fontWeight:FontWeight.bold)),...scores.entries.map((e)=>Text('${(state['players'] as List? ?? []).where((x)=>x['id']==e.key).map((x)=>x['name']).firstOrNull??e.key}: ${e.value}'))]))
    ])));
  }
  Widget _buildUno(){
    final hand=(state['unoHand'] as List? ?? []).cast<Map>();final top=(state['unoTop'] as Map?)?.cast<String,dynamic>();final myTurn=state['unoMyTurn']==true;
    Color cardColor(String c)=>{'أحمر':const Color(0xFFE34B4B),'أصفر':const Color(0xFFF0C94D),'أخضر':const Color(0xFF37B879),'أزرق':const Color(0xFF3478D4),'أسود':const Color(0xFF252A36)}[c]??Colors.grey;
    return Scaffold(appBar:AppBar(title:const Text('UNO')),body:SafeArea(child:ListView(padding:const EdgeInsets.all(14),children:[
      card(Column(children:[Text(myTurn?'دورك الآن':'انتظر دورك',style:TextStyle(color:myTurn?gold:muted,fontSize:20,fontWeight:FontWeight.bold)),Text('الدور على: ${(state['players'] as List? ?? []).where((x)=>x['id']==state['unoCurrentId']).map((x)=>x['name']).firstOrNull??''}',style:const TextStyle(color:muted)),Text('اللون الحالي: ${state['unoColor']??''} • أوراق السحب: ${state['unoPendingDraw']??0}',style:const TextStyle(color:muted))])),
      const SizedBox(height:16),Center(child:Column(children:[const Text('الورقة الحالية',style:TextStyle(color:muted)),const SizedBox(height:8),if(top!=null)Container(width:112,height:158,decoration:BoxDecoration(color:cardColor((top['color']??'').toString()),borderRadius:BorderRadius.circular(18),border:Border.all(color:Colors.white,width:3)),alignment:Alignment.center,child:Text('${top['value']}',style:const TextStyle(color:Colors.white,fontSize:28,fontWeight:FontWeight.w900)))])),
      const SizedBox(height:18),Text('أوراقك (${hand.length})',style:const TextStyle(color:gold,fontWeight:FontWeight.bold)),const SizedBox(height:8),Wrap(spacing:8,runSpacing:8,children:hand.map((c)=>InkWell(onTap:!myTurn||busy?null:() async {String chosen='أحمر';if(c['color']=='أسود'){final v=await showDialog<String>(context:context,builder:(ctx)=>SimpleDialog(title:const Text('اختار اللون'),children:['أحمر','أصفر','أخضر','أزرق'].map((v)=>SimpleDialogOption(onPressed:()=>Navigator.pop(ctx,v),child:Text(v))).toList()));if(v==null)return;chosen=v;} _gameAction('play',extra:{'cardId':c['id'],'chosenColor':chosen});},child:Container(width:66,height:100,decoration:BoxDecoration(color:cardColor((c['color']??'').toString()),borderRadius:BorderRadius.circular(12),border:Border.all(color:Colors.white,width:2)),alignment:Alignment.center,child:Text('${c['value']}',textAlign:TextAlign.center,style:const TextStyle(color:Colors.white,fontWeight:FontWeight.bold,fontSize:17))))).toList()),
      const SizedBox(height:16),Row(children:[Expanded(child:FilledButton(onPressed:myTurn&&!busy?()=>_gameAction('draw'):null,child:Text((state['unoPendingDraw']??0)>0?'سحب ${state['unoPendingDraw']} أوراق':'سحب ورقة'))),const SizedBox(width:8),Expanded(child:OutlinedButton(onPressed:hand.length==1?()=>_gameAction('callUno'):null,child:const Text('UNO!')))]),
      if(state['winner']!=null)card(Text('الفائز: ${state['winner']}',style:const TextStyle(color:gold,fontSize:22))),if(error.isNotEmpty)Text(error,style:const TextStyle(color:gold))
    ])));
  }
  String _phaseName(String p)=>{'lobby':'في انتظار بدء اللعبة','night':'الليل • وقت تنفيذ المهمة','day':'النهار • وقت التصويت','ended':'انتهت اللعبة'}[p]??p;
  String _actionTitle(String r)=>{'مافيا':'اختر هدف المافيا','طبيب':'اختر من تريد حمايته','محقق':'اختر من تريد التحقيق معه'}[r]??'اختيار';
  IconData _roleIcon(String r)=>{'مافيا':Icons.masks,'طبيب':Icons.medical_services,'محقق':Icons.search,'مواطن':Icons.person}[r]??Icons.hourglass_empty;
}
