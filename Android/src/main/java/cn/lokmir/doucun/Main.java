package cn.lokmir.doucun;

import android.app.*;
import android.content.*;
import android.content.res.Configuration;
import android.graphics.*;
import android.graphics.drawable.*;
import android.net.Uri;
import android.media.AudioAttributes;
import android.media.AudioManager;
import android.os.*;
import android.provider.Settings;
import android.util.*;
import android.view.*;
import android.widget.*;
import android.webkit.*;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import java.util.*;
import java.util.concurrent.*;
import java.io.*;
import org.json.*;

public class Main extends Activity {
    Store db;
    MediaCache media;
    TextView usage;
    boolean preparingShare;
    LinearLayout root,body;
    FrameLayout host;
    EditText input;
    TextView progress;
    String draft="",page="主页",lastClip="",warning="";
    String retry="";
    boolean dark,resumed,checkClip,loading,wasBusy;
    int ink,sub,card,accent;
    WebView web;
    int epoch;
    Thread reader;
    JSONObject snapshot;
    String expected="",source="",route="",original="";
    int pageAttempts;
    final FailureTrace pageTrace=new FailureTrace();
    int httpStatus;
    boolean failed;

    final String[] topics={"保存设置","外观","最近保存","故障记录","使用与隐私","使用说明"};
    final String[] details={"手机相册与实况照片","显示模式与主题色","保留时间、缓存上限与清理","记录失败、导出汇总","软件权限与网页会话","图文教程与操作手势"};
    // Indices 0–2 are persisted by older versions.
    static final int DEFAULT_TONE=5;
    int themeColor,themeInk;
    static final String[] tones={"松针","午夜蓝","桑葚","青瓷","陶土","雨青","石榴","杏茶","麦金","橄榄","鼠尾草","孔雀青","冰川蓝","群青","暮蓝","藤萝","豆沙","石墨"};
    static final int[] palette={0xff28645C,0xff344B70,0xff754966,0xff80B5AA,0xffC47553,0xff8399AD,0xff9E424B,0xffE1AA76,0xffD1B363,0xff828C58,0xffA5BCA1,0xff246679,0xff89BDDA,0xff4665A4,0xff5C568E,0xffAA94C5,0xffD4959F,0xff525962};
    static final int[] lightInk={0xff20584F,0xff314969,0xff683A59,0xff285F58,0xff873F24,0xff415A70,0xff8D303C,0xff804922,0xff705315,0xff505C2C,0xff3F6044,0xff18576A,0xff275A76,0xff354F89,0xff51477D,0xff674B83,0xff864050,0xff454B54};
    static final int[] darkInk={0xff85CBBB,0xff9BB8E5,0xffDDA4C5,0xff98D4C7,0xffEEA583,0xffB1CBE2,0xffF39DA6,0xffF3BC87,0xffEACA79,0xffC0CE8C,0xffBCDAB9,0xff7FC8DA,0xff9ED5F2,0xff9FBFFF,0xffBCB4EF,0xffD4B8F3,0xffEFB3BE,0xffC4CBD5};
    int toneIndex(){
        int i=db.p.getInt("tone",DEFAULT_TONE);
        return i>=0&&i<tones.length?i:DEFAULT_TONE;
    }
    final String[] modes={"跟随系统","浅色","深色"};
    final ExecutorService thumbs=Executors.newFixedThreadPool(3);
    final LinkedHashMap<Uri,JSONObject> selected=new LinkedHashMap<>();
    final ArrayList<Uri> queue=new ArrayList<>();
    int step;
    boolean awaiting,queueWx;
    long clipStamp;
    boolean refreshing;
    Runnable refreshGallery,refreshLocal;
    String resolutionStatus="";
    boolean manualPage;
    DownloadQueue downloads;
    TextView queueButton;
    String observed="";
    boolean queuedPage,choosingDuplicate,recoverOnReturn;
    boolean pending(){return db.p.contains("todo");}
    void continueTask(String only){
        if(Transfer.busy||loading)return;
        String pageUrl=db.p.getString("source","");
        if(!Parser.allowed(pageUrl,false)){toast("作品地址已失效，请放弃后重新粘贴");return;}
        wasBusy=true;
        JSONArray resume=db.array("todo");
        if(resume.length()==1&&resume.optJSONObject(0)!=null)resume.optJSONObject(0).remove("renewed");
        Transfer.begin(this,resume,db.p.getString("work",""),PublicPage.MOBILE,pageUrl,db.p.getString("original",""),only);
    }
    void controls(){
        if(!Transfer.busy||Transfer.stop)return;
        dialog("保存任务").setItems(new String[]{"暂停保存","取消当前保存"},(d,i)->Transfer.halt(i==1)).show();
    }
    void recovery(){
        JSONArray tasks=db.array("todo");
        String[] labels=new String[tasks.length()+3];
        labels[0]="继续保存全部";labels[1]="刷新地址后重试";labels[2]="放弃未完成任务";
        for(int n=0;n<tasks.length();n++)labels[n+3]="重试"+Tasks.label(tasks.optJSONObject(n).optString("id"));
        dialog("剩余 "+tasks.length()+" 项").setItems(labels,(d,i)->{
            if(i==2){db.clearTask();Transfer.status="";failed=false;show("主页");drain();return;}
            if(i==1){autoRenew=false;refreshing=true;resolvePage(db.p.getString("source",""),false);return;}
            continueTask(i==0?null:tasks.optJSONObject(i-3).optString("id"));
        }).setNegativeButton("稍后",null).show();
    }
    void queueStatus(){
        if(queueButton==null)return;
        int count=downloads.count(),errors=downloads.errors().size();
        queueButton.setVisibility(count+errors==0?View.GONE:View.VISIBLE);
        queueButton.setText("下载队列 · 等待 "+count+" 条  ›");
    }
    void manageDownloads(){
        ArrayList<String> links=new ArrayList<>(downloads.pending());
        int count=links.size();
        links.addAll(downloads.errors());
        String[] labels=new String[links.size()];
        for(int i=0;i<links.size();i++)labels[i]=(i<count?"等待 "+(i+1):"失败")+"  "+DownloadQueue.identity(links.get(i)).replace("https://v.douyin.com/","").replace("work:","");
        AlertDialog.Builder list=dialog("下载队列").setItems(labels,(d,i)->{
            String link=links.get(i);
            AlertDialog.Builder choice=dialog(i<count?"等待下载":"下载失败").setMessage(link)
                .setNegativeButton("取消",null).setNeutralButton("移除",(a,n)->{downloads.remove(link);queueStatus();});
            if(i>=count)choice.setPositiveButton("重新排队",(a,n)->{enqueue(link);drain();});
            choice.show();
        }).setNegativeButton("关闭",null);
        if(count>0)list.setNeutralButton("清空等待",(a,n)->dialog("清空所有等待项？").setMessage("当前下载和缓存不受影响。")
            .setNegativeButton("取消",null).setPositiveButton("清空",(d,i)->{downloads.clearWaiting();queueStatus();}).show());
        if(links.size()>count)list.setPositiveButton("重试失败项",(a,n)->{downloads.retryAll();queueStatus();drain();});
        list.show();
    }
    boolean enqueue(String link){
        boolean active=loading||Transfer.busy||choosingDuplicate||pending();
        boolean added=downloads.offer(link,active?original:"");
        if(added&&active)toast("已加入下载队列，等待 "+downloads.count()+" 条");
        queueStatus();return added;
    }
    void inspectCopy(String link,long timestamp){
        if(!Tasks.newCopy(observed,clipStamp,link,timestamp))return;
        observed=link;clipStamp=timestamp;
        enqueue(link);
    }
    // A preview or settings dialog can hold focus instead of the activity.
    boolean foregroundWindow(){
        if(hasWindowFocus())return true;
        for(View window:android.view.inspector.WindowInspector.getGlobalWindowViews())
            if(window.hasWindowFocus()&&window.isShown())return true;
        return false;
    }
    void drain(){
        if(removing)return;
        if(!resumed||isFinishing()||isDestroyed()||!foregroundWindow())return;
        if(checkClip){
            checkClip=false;
            recoverOnReturn=!Transfer.busy&&pending();
            ClipData clip=readClip();
            if(clip!=null)inspectCopy(Parser.link(clipText(clip)),clip.getDescription().getTimestamp());
        }
        if(loading||Transfer.busy||choosingDuplicate)return;
        if(Transfer.refreshVideo&&pending()){update.run();return;}
        if(pending()){
            String state=db.p.getString("state","");
            if(state.equals("running")&&recoverOnReturn){recoverOnReturn=false;continueTask(null);return;}
            if(!state.equals("failed")||downloads.count()==0)return;
            // Re-resolve failed works later, keeping cached successes and their order.
            String page=db.p.getString("source","");
            if(!Parser.allowed(page,false))return;
            downloads.finish(page,true);
            db.clearTask();
        }
        String link=downloads.claim();
        if(link==null)return;
        queueStatus();
        queuedPage=true;resolvePage(link,false);
    }
    void finishPageTask(boolean error){
        downloads.finish(source,error);
        queuedPage=false;queueStatus();
        if(downloads.count()>0)host.post(this::drain);
    }
    boolean autoRenew,albumRecovery;
    JSONArray replacement(JSONObject response,JSONArray tasks){
        if(response.optBoolean("hasStructuredAlbum")||response.optBoolean("hasStructuredImages"))return new JSONArray();
        try{return Parser.renewedVideo(db.p.getString("work",""),response.optString("page"),db.array("todo"),tasks);}
        catch(JSONException e){return new JSONArray();}
    }
    void displayStatus(String text){
        if(progress==null)return;
        progress.setText(text);
        if(!page.equals("主页"))progress.setVisibility(text.isEmpty()?View.GONE:View.VISIBLE);
    }
    void resolving(String text){
        resolutionStatus=text;
        displayStatus(text);
    }
    final Runnable update=()->{
        if(isDestroyed()||isFinishing())return;
        if(Transfer.busy){
            wasBusy=true;
            displayStatus(Transfer.status+"   管理");
            return;
        }
        if(loading)return;
        if(Transfer.refreshVideo&&resumed&&pending()){
            Transfer.refreshVideo=false;
            albumRecovery=Transfer.refreshAlbum;autoRenew=!albumRecovery;Transfer.refreshAlbum=false;refreshing=true;wasBusy=false;
            resolvePage(db.p.getString("source",""),false);
            if(loading)resolving("正在刷新未完成项地址   取消");
            return;
        }
        if(wasBusy){
            buzz();wasBusy=false;
            if((Transfer.status.contains("失败")||Transfer.status.contains("已停止"))&&input!=null&&input.length()==0)input.setText(retry);
        }
        if(page.equals("主页"))show("主页");
        else{
            displayStatus(Transfer.status);
            if(refreshGallery!=null)refreshGallery.run();
            if(usage!=null)measureCache(false);
        }
        host.post(this::drain);
    };
    int sp(int n){
        return Math.round(android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP,n,getResources().getDisplayMetrics()));
    }
    int dp(int n){return Math.round(n*getResources().getDisplayMetrics().density);}
    LinearLayout.LayoutParams lp(int w,int h){return new LinearLayout.LayoutParams(w,h);}
    LinearLayout row(){
        LinearLayout l=new LinearLayout(this);l.setGravity(Gravity.CENTER_VERTICAL);return l;
    }
    LinearLayout column(){LinearLayout l=row();l.setOrientation(LinearLayout.VERTICAL);l.setGravity(Gravity.START);return l;}
    GradientDrawable shape(int color,int radius){
        GradientDrawable d=new GradientDrawable();d.setColor(color);d.setCornerRadius(dp(radius));return d;
    }
    TextView label(String s,int size,int color,boolean bold){
        TextView t=new TextView(this);t.setText(s);t.setTextSize(size);t.setTextColor(color);
        t.setGravity(Gravity.CENTER_VERTICAL);if(bold)t.setTypeface(Typeface.DEFAULT_BOLD);return t;
    }
    void click(View v,Runnable action){
        v.setOnClickListener(x->action.run());
        v.setForeground(new RippleDrawable(android.content.res.ColorStateList.valueOf(0x18888888),null,shape(Color.WHITE,14)));
    }
    TextView action(String s,Runnable run){
        TextView t=label(s,16,accent,true);t.setGravity(Gravity.CENTER);t.setMinHeight(dp(46));t.setMinWidth(dp(48));click(t,run);return t;
    }
    void add(View v,int gap){
        LinearLayout.LayoutParams p=lp(-1,-2);p.topMargin=dp(gap);body.addView(v,p);
    }
    TextView note(String s){TextView t=label(s,13,sub,false);t.setLineSpacing(dp(3),1);add(t,10);return t;}
    void toast(String s){Toast.makeText(this,s,Toast.LENGTH_SHORT).show();}
    void buzz(){root.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK);}
    void remember(){if(input!=null)draft=input.getText().toString();}
    public void onCreate(Bundle b){
        super.onCreate(b);db=new Store(this);media=new MediaCache(db);
        String previous=db.p.getString("movieAudio",null);
        if(previous!=null)try{
            getContentResolver().releasePersistableUriPermission(Uri.parse(previous),Intent.FLAG_GRANT_READ_URI_PERMISSION);
        }catch(SecurityException|IllegalArgumentException ignored){}
        if(previous!=null||db.p.contains("movieRevision"))db.p.edit().remove("movieAudio").remove("movieRevision").apply();
        MediaCache.maintenance.execute(()->DownloadRemoval.organize(media));
        downloads=new DownloadQueue(db);
        host=new FrameLayout(this);setContentView(host);
        host.setOnApplyWindowInsetsListener((v,w)->{
            v.setPadding(w.getSystemWindowInsetLeft(),w.getSystemWindowInsetTop(),w.getSystemWindowInsetRight(),w.getSystemWindowInsetBottom());return w;
        });
        if(b!=null){draft=b.getString("draft","");lastClip=b.getString("clip","");observed=b.getString("observed","");clipStamp=b.getLong("stamp");}
        show("主页");Transfer.changed=update;
        incoming(getIntent());
    }
    protected void onSaveInstanceState(Bundle b){remember();b.putString("draft",draft);b.putString("clip",lastClip);b.putString("observed",observed);b.putLong("stamp",clipStamp);super.onSaveInstanceState(b);}
    protected void onNewIntent(Intent i){super.onNewIntent(i);incoming(i);}
    void incoming(Intent i){
        if(Intent.ACTION_SEND.equals(i.getAction())){
            String s=i.getStringExtra(Intent.EXTRA_TEXT);i.setAction(null);
            if(s!=null){
                String link=Parser.link(s);
                if(link==null){toast("请分享一条抖音或小红书作品链接");return;}
                enqueue(link);host.post(this::drain);return;
            }
        }
    }
    protected void onResume(){super.onResume();if(refreshLocal!=null&&!awaiting)refreshLocal.run();resumed=true;checkClip=true;measureCache(false);host.post(this::drain);}
    protected void onPause(){clearSuggestion();resumed=false;super.onPause();}
    public void onWindowFocusChanged(boolean focus){
        super.onWindowFocusChanged(focus);
        if(focus)drain();
    }
    ClipData readClip(){
        try{return getSystemService(ClipboardManager.class).getPrimaryClip();}
        catch(Exception ignored){toast("无法读取剪贴板，请手动粘贴或检查权限");return null;}
    }
    String clipText(ClipData clip){
        if(clip==null||clip.getItemCount()==0)return "";
        ClipData.Item item=clip.getItemAt(0);
        if(item.getText()!=null)return item.getText().toString();
        return item.getUri()!=null?item.getUri().toString():"";
    }
    TextView suggestion;
    void clearSuggestion(){
        if(suggestion==null)return;
        suggestion.setText("");
        suggestion.setOnClickListener(null);
        suggestion.setVisibility(View.GONE);
    }
    void showSuggestion(){
        clearSuggestion();
        if(input==null||suggestion==null||loading||removing)return;
        ClipData clip=readClip();
        String text=clipText(clip);
        if(text.isEmpty()||text.length()>16384||text.trim().isEmpty())return;
        android.os.PersistableBundle extras=clip.getDescription().getExtras();
        if(extras!=null&&extras.getBoolean("android.content.extra.IS_SENSITIVE",false))return;
        long stamp=clip.getDescription().getTimestamp();
        suggestion.setText(text.replaceAll("\\s+"," ").trim());
        suggestion.setVisibility(View.VISIBLE);
        click(suggestion,()->acceptPaste(text,stamp));
    }
    void acceptPaste(String text,long stamp){
        clearSuggestion();
        if(input==null||loading||removing||choosingDuplicate||text.isEmpty())return;
        String link=Parser.link(text);
        input.setText(link==null?text:link);
        input.setSelection(input.length());
        if(link==null)return;
        observed=link;clipStamp=stamp;
        getSystemService(android.view.inputmethod.InputMethodManager.class).hideSoftInputFromWindow(input.getWindowToken(),0);
        input.clearFocus();
        save();
    }
    String clipboard(){return clipText(readClip());}
    protected void onDestroy(){
        if(removalDialog!=null)removalDialog.dismiss();
        if(movieShare!=null)movieShare.cancel();
        if(Transfer.changed==update)Transfer.changed=null;
        closeGuide();closeWeb();thumbs.shutdownNow();super.onDestroy();
    }
    public void onBackPressed(){
        if(page.equals("主页"))super.onBackPressed();
        else show(page.equals("分享")||page.equals("设置")?"主页":"设置");
    }
    WebView guide;
    void closeGuide(){
        if(guide==null)return;
        if(guide.getParent() instanceof ViewGroup)((ViewGroup)guide.getParent()).removeView(guide);
        guide.destroy();guide=null;
    }
    void show(String name){
        closeGuide();
        if(galleryScan!=null)galleryScan.cancel(true);
        galleryItems=null;
        usage=null;queueButton=null;refreshGallery=null;refreshLocal=null;progress=null;
        remember();clearSuggestion();suggestion=null;input=null;page=name;
        int mode=db.p.getInt("mode",0),tone=toneIndex();
        dark=mode==2||(mode==0&&(getResources().getConfiguration().uiMode&48)==32);
        ink=dark?0xfff6f6f7:0xff202124;sub=dark?0xffb2b2bb:0xff73757b;card=dark?0xff202024:Color.WHITE;
        int base=themeColor=palette[tone];
        themeInk=Color.valueOf(base).luminance()>.179f?Color.BLACK:Color.WHITE;
        accent=dark?darkInk[tone]:lightInk[tone];
        int bg=dark?Color.BLACK:Color.WHITE;
        host.setBackground(new GradientDrawable(GradientDrawable.Orientation.TL_BR,new int[]{
            Color.valueOf(base).toArgb() & 0xffffff | (dark?0x30000000:0x1b000000),
            (base&0xffffff)|(dark?0x0a000000:0x0d000000)}));
        getWindow().setBackgroundDrawable(new ColorDrawable(bg));
        getWindow().getDecorView().setSystemUiVisibility(dark?0:View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);
        getWindow().setStatusBarColor(bg);getWindow().setNavigationBarColor(bg);
        if(root!=null)host.removeView(root);
        root=column();host.addView(root,new FrameLayout.LayoutParams(-1,-1));
        LinearLayout head=row();head.setPadding(dp(18),dp(3),dp(16),dp(3));
        boolean top=name.equals("主页")||name.equals("设置");
        if(top){
            ImageView icon=new ImageView(this);icon.setImageResource(R.drawable.icon);icon.setBackground(shape(Color.BLACK,18));
            icon.setClipToOutline(true);head.addView(icon,dp(30),dp(30));
        }else if(name.equals("分享")){
            galleryLeft=new ImageButton(this);
            galleryLeft.setImageResource(R.drawable.gallery_back);
            galleryLeft.setScaleType(ImageView.ScaleType.CENTER);
            galleryLeft.setColorFilter(accent);
            galleryLeft.setContentDescription("退出");
            galleryLeft.setBackground(null);
            click(galleryLeft,this::onBackPressed);
            head.addView(galleryLeft,dp(48),dp(46));
        }else head.addView(action("‹ 返回",this::onBackPressed));
        TextView title=label(top?"  DouCun":name,18,ink,true);
        if(!top)title.setGravity(Gravity.CENTER);
        head.addView(title,new LinearLayout.LayoutParams(0,-2,1));
        if(name.equals("主页")){
            ImageButton settings=new ImageButton(this);
            settings.setImageResource(R.drawable.home_settings);
            settings.setContentDescription("设置");
            settings.setPadding(dp(11),dp(11),dp(11),dp(11));
            settings.setScaleType(ImageView.ScaleType.FIT_CENTER);
            settings.setBackground(null);
            settings.setColorFilter(ink);
            click(settings,()->show("设置"));
            head.addView(settings,dp(46),dp(46));
        }
        else if(name.equals("分享")){
            modeButton=action(selecting?"取消":"选择",this::toggleSelectionMode);
            head.addView(modeButton);
        }
        else head.addView(action("完成",()->show("主页")));
        root.addView(head,-1,-2);
        View line=new View(this);line.setBackgroundColor(0x23888888);root.addView(line,-1,1);
        if(!name.equals("主页")){
            progress=action("",this::progressAction);
            progress.setTextSize(13);progress.setMinHeight(dp(36));root.addView(progress,-1,-2);
            displayStatus(loading?resolutionStatus:Transfer.busy?Transfer.status+"   管理":"");
        }
        if(name.equals("使用说明")){
            guide=new WebView(this);
            guide.setBackgroundColor(bg);
            WebSettings options=guide.getSettings();
            options.setBlockNetworkLoads(true);
            options.setAllowFileAccess(false);
            options.setAllowContentAccess(false);
            options.setJavaScriptEnabled(true);
            guide.setWebViewClient(new WebViewClient(){
                @Override public boolean shouldOverrideUrlLoading(WebView v,WebResourceRequest request){return true;}
            });
            root.addView(guide,new LinearLayout.LayoutParams(-1,0,1));
            guide.loadUrl("file:///android_asset/Guide.html#android&"+(dark?"dark":"light"));
            return;
        }
        ScrollView scroll=name.equals("分享")?new GalleryScroll():new ScrollView(this);scroll.setVerticalScrollBarEnabled(false);
        if(scroll instanceof GalleryScroll){
            FrameLayout galleryLayer=new FrameLayout(this);
            root.addView(galleryLayer,new LinearLayout.LayoutParams(-1,0,1));
            galleryLayer.addView(scroll,-1,-1);
        }else root.addView(scroll,new LinearLayout.LayoutParams(-1,0,1));
        body=column();int pad=dp(name.equals("分享")?6:18);
        body.setPadding(pad,dp(6),pad,dp(24));scroll.addView(body,-1,-2);
        switch(name){
            case "主页": home();break;
            case "分享": gallery(title);break;
            case "设置":
                add(label(" 设置",18,ink,true),14);
                for(int i=0;i<topics.length;i+=2)pair(tile(i),i+1<topics.length?tile(i+1):new Space(this));
                centered("DouCun Android 2.3.0  ·  Build 63\n版权所有@lokmir");break;
            default: settings(name);
        }
    }
    void centered(String s){TextView t=label(s,12,sub,false);t.setGravity(Gravity.CENTER);t.setLineSpacing(dp(4),1);add(t,22);}
    static final String[] paths={
        "M5 14v6h18v-6 M14 2v13m-5-5 5 5 5-5",
        "M13 3a10 10 0 1 0 2 0 M14 8a5 5 0 1 0 1 0 M14 13h.2",
        "M14 23C1 24 0 5 13 4C26 2 28 17 20 16Q14 15 16 20Q17 23 14 23 M9 11h.5 M14 8h.5 M19 10h.5",
        "M7 6h17v16H7z M3 18V3h16 M8 20l5-6 3 3 3-4 5 6 M12 10h.5",
        "M14 23H5V3h15v8 M9 8h7 M9 12h4 M19 14a4 4 0 1 0 .1 0 M22 21l4 4",
        "M6 15V8a2 2 0 0 1 4 0v5V5a2 2 0 0 1 4 0v8V6a2 2 0 0 1 4 0v8V9a2 2 0 0 1 4 0v9Q20 27 11 24L3 16Q2 12 6 15",
        "M12 3h4l1 3 3 1 3-1 2 4-3 3v2l3 3-2 4-4-1-2 1-1 3h-4l-1-3-3-1-3 1-2-4 3-3v-2l-3-3 2-4 4 1 2-1z M14 10a4 4 0 1 0 .1 0",
        "M3 13L25 3l-6 21-6-7-10-4 M13 17L25 3",
        "M14 7Q9 3 2 5V22Q9 20 14 24Q19 20 26 22V5Q19 3 14 7V24"
    };
    View glyph(int index,Runnable run,String desc){return glyph(index,run,desc,index==6?accent:ink);}
    View glyph(int index,Runnable run,String desc,int color){
        View v=new View(this){
            final Paint pen=new Paint(Paint.ANTI_ALIAS_FLAG);
            final Path path=androidx.core.graphics.PathParser.createPathFromPathData(paths[index]);
            protected void onDraw(Canvas c){
                float size=dp(27);c.translate((getWidth()-size)/2,(getHeight()-size)/2);c.scale(size/28,size/28);
                pen.setStyle(Paint.Style.STROKE);pen.setStrokeWidth(1.8f);pen.setStrokeJoin(Paint.Join.ROUND);
                pen.setStrokeCap(Paint.Cap.ROUND);pen.setColor(color);c.drawPath(path,pen);
            }
        };
        if(run!=null){click(v,run);v.setContentDescription(desc);}return v;
    }
    View homeAction(boolean download,Runnable run){
        LinearLayout box=column();
        box.setGravity(Gravity.CENTER);
        box.setPadding(0,dp(3),0,dp(15));
        box.setBackground(shape(card,999));
        box.setClipToOutline(true);
        ImageButton button=new ImageButton(this);
        button.setImageResource(download?R.drawable.home_download:R.drawable.home_share);
        button.setBackground(null);
        button.setImageTintList(android.content.res.ColorStateList.valueOf(accent));
        String title=download?"保存":"分享";
        button.setContentDescription(title);
        button.setTag(download?"下载视频":"分享内容");
        int diameter=dp(48), gap=diameter-dp(20);
        // Keep the 48 dp touch target while leaving 7 dp below the glyph.
        button.setPadding(gap/2,gap-dp(7),gap-gap/2,dp(7));
        button.setScaleType(ImageView.ScaleType.FIT_CENTER);
        button.setElevation(0);
        button.setOnClickListener(v->run.run());
        button.setForeground(new RippleDrawable(android.content.res.ColorStateList.valueOf(0x20888888),null,new InsetDrawable(shape(Color.WHITE,20),dp(4))));
        box.setOnClickListener(v->button.performClick());
        box.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        box.addView(button,diameter,diameter);
        TextView caption=label(title,13,ink,false);
        caption.setGravity(Gravity.CENTER);
        caption.setIncludeFontPadding(false);
        caption.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        caption.setOnClickListener(v->button.performClick());
        box.addView(caption,LinearLayout.LayoutParams.MATCH_PARENT,LinearLayout.LayoutParams.WRAP_CONTENT);
        return box;
    }
    View tile(int i){return tile(i==5?8:i==0?0:i+1,topics[i],i==1?tones[toneIndex()]+" · 主题色":details[i],()->show(topics[i]));}
    View tile(int icon,String title,String text,Runnable run){
        LinearLayout box=column();box.setMinimumHeight(dp(142));box.setBackground(shape(card,16));box.setPadding(dp(15),dp(15),dp(12),dp(14));
        box.addView(glyph(icon,null,null),dp(27),dp(27));
        TextView t=label(title+" ›",16,ink,true);t.setPadding(0,dp(10),0,dp(4));box.addView(t);
        if(!text.isEmpty()){
            TextView description=label(text,13,sub,false);description.setMinLines(2);box.addView(description);
        }
        click(box,run);return box;
    }
    void pair(View a,View b){
        LinearLayout r=row();r.setBaselineAligned(false);
        r.addView(a,new LinearLayout.LayoutParams(0,-2,1));
        r.addView(new Space(this),dp(12),1);
        r.addView(b,new LinearLayout.LayoutParams(0,-2,1));
        add(r,12);
    }
    void progressAction(){
        if(Transfer.busy){controls();return;}
        if(loading){
            closeWeb();albumRecovery=false;autoRenew=false;refreshing=false;
            displayStatus("已取消");finishPageTask(false);return;
        }
        if(failed){
            if(pending()){recovery();return;}
            if(!page.equals("主页")||input==null||input.length()==0)resolvePage(lastClip,false);
            else save();
        }
    }
    static final float HOME_TITLE_SP=46f/3;
    void home(){
        LinearLayout bar=row();bar.setPadding(dp(18),0,dp(14),0);bar.setBackground(shape(card,999));
        input=new EditText(this);input.setTextSize(16);input.setHint("粘贴链接或分享文案");input.setHintTextColor(sub);
        input.setBackground(null);input.setTextColor(ink);input.setMaxLines(3);input.setText(draft);input.setEnabled(!loading);
        input.setMinHeight(dp(54));bar.addView(input,new LinearLayout.LayoutParams(0,-2,1));
        suggestion=label("",15,accent,true);
        suggestion.setSingleLine(true);
        suggestion.setEllipsize(android.text.TextUtils.TruncateAt.END);
        suggestion.setGravity(Gravity.CENTER);
        suggestion.setPadding(dp(16),0,dp(16),0);
        suggestion.setBackground(shape(card,12));
        suggestion.setVisibility(View.GONE);
        root.addView(suggestion,-1,dp(48));
        input.setOnClickListener(v->showSuggestion());
        input.setOnFocusChangeListener((v,focus)->{if(!focus)clearSuggestion();});
        input.setOnApplyWindowInsetsListener((v,insets)->{
            if(Build.VERSION.SDK_INT>=30&&!insets.isVisible(WindowInsets.Type.ime()))clearSuggestion();
            return v.onApplyWindowInsets(insets);
        });
        TextView paste=action(input.length()==0?"粘贴":"清空",()->{
            if(loading)return;
            if(input.length()>0)input.setText("");
            else{
                ClipData clip=readClip();
                if(clip!=null)acceptPaste(clipText(clip),clip.getDescription().getTimestamp());
            }
        });
        input.addTextChangedListener(new android.text.TextWatcher(){
            public void afterTextChanged(android.text.Editable e){clearSuggestion();paste.setText(e.length()==0?"粘贴":"清空");}
            public void onTextChanged(CharSequence s,int a,int b,int c){}
            public void beforeTextChanged(CharSequence s,int a,int b,int c){}
        });
        paste.setTextSize(HOME_TITLE_SP);
        bar.addView(paste);add(bar,16);
        JSONArray recent=db.array("recent");
        pair(homeAction(true,this::save),homeAction(false,()->openGallery(true)));
        progress=action(loading?resolutionStatus:Transfer.status,this::progressAction);
        add(progress,4);
        if(!loading&&!Transfer.busy&&Transfer.status.isEmpty())progress.setMinHeight(0);
        if(Transfer.busy){progress.setText(Transfer.status+"   管理");wasBusy=true;}
        if(!Transfer.busy&&pending())option("继续保存或单项重试",db.array("todo").length()+" 项",this::recovery);
        if(!warning.isEmpty())note(warning);
        queueButton=action("下载队列",this::manageDownloads);
        queueButton.setBackground(shape(card,16));add(queueButton,6);queueStatus();
        if(checkClip||downloads.count()>0)host.post(this::drain);
        if(db.on("history")){
            LinearLayout panel=column();
            panel.setBackground(shape(card,26));
            panel.setPadding(dp(12),dp(4),dp(12),dp(12));
            add(panel,14);
            LinearLayout recentLink=row();
            recentLink.setBaselineAligned(false);
            recentLink.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);
            recentLink.setMinimumHeight(dp(46));
            recentLink.setPadding(dp(2)+8+dp(1),0,0,0); // 保留原有 8 像素偏移，再右移 1 dp。
            TextView recentTitle=label("最近保存",15,ink,true);
            recentTitle.setTextSize(HOME_TITLE_SP);
            Rect firstGlyph=new Rect();
            recentTitle.getPaint().getTextBounds("最",0,1,firstGlyph);
            recentTitle.setTranslationX(-firstGlyph.left);
            recentTitle.setIncludeFontPadding(false);
            recentLink.addView(recentTitle);
            ImageView arrow=new ImageView(this);
            arrow.setImageResource(R.drawable.recent_chevron);
            int arrowHeight=Math.round(recentTitle.getTextSize()*.48f);
            LinearLayout.LayoutParams arrowParams=lp(Math.round(arrowHeight*.8f),arrowHeight);
            arrowParams.setMarginStart(dp(6));
            recentLink.addView(arrow,arrowParams);
            Rect titleBounds=new Rect();
            recentTitle.getPaint().getTextBounds("最近保存",0,4,titleBounds);
            recentLink.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,or,ob)->{
                float center=recentTitle.getTop()+recentTitle.getBaseline()+titleBounds.exactCenterY();
                if(titleBounds.isEmpty())center=recentTitle.getTop()+recentTitle.getHeight()/2f;
                arrow.setTranslationY(center+dp(1)+1-arrow.getTop()-arrow.getHeight()/2f);
            });
            click(recentLink,()->openGallery(false));
            panel.addView(recentLink,-1,-2);
            if(recent.length()==0)panel.addView(label("下载后可在这里预览，点「分享」可选取文件存入相册。",13,sub,false));
            GridLayout grid=grid(panel);
            for(int i=0;i<Math.min(12,recent.length());i++){
                JSONArray items=recent.optJSONObject(i).optJSONArray("items");
                JSONObject cover=items.optJSONObject(0);
                for(int n=1;n<items.length()&&expired(cover);n++)cover=items.optJSONObject(n);
                cell(grid,cover,items,null);
            }
        }
        LinearLayout remove=row();
        remove.setBaselineAligned(false);
        remove.setGravity(Gravity.CENTER);
        remove.setMinimumHeight(dp(58));
        remove.setBackground(shape(card,999));
        remove.setClipToOutline(true);
        ImageView trash=new ImageView(this);
        int diameter=dp(16)+sp(24);
        trash.setColorFilter(dark?0xffd99b9f:0xff863f46);
        trash.setImageResource(R.drawable.home_trash);
        trash.setPadding(dp(8),dp(8),dp(8),dp(8));
        remove.addView(trash,diameter,diameter);
        remove.addView(new Space(this),dp(9),1);
        TextView removalTitle=label("删除所有内容",16,dark?0xffd99b9f:0xff863f46,true);
        removalTitle.setTextSize(HOME_TITLE_SP);
        removalTitle.setGravity(Gravity.CENTER);
        removalTitle.setIncludeFontPadding(false);
        remove.addView(removalTitle);
        click(remove,this::reviewRemoval);
        add(remove,20);
        note("同时删除 App 缓存和手机相册中的下载内容").setGravity(Gravity.CENTER);
        centered("版权所有@lokmir");
    }
    private static volatile boolean removing;
    private AlertDialog removalDialog;
    private boolean canRemove(){
        return !loading&&!Transfer.busy&&!pending()&&!preparingShare&&movieShare==null&&!choosingDuplicate;
    }
    private void finishRemoval(){
        removalDialog=null;removing=false;
        if(!isDestroyed()&&!isFinishing())host.post(this::drain);
    }
    void reviewRemoval(){reviewRemoval(null);}
    void reviewRemoval(Set<Uri> subset){
        if(removing||!canRemove()){toast("请先完成下载或分享");return;}
        removing=true;
        AlertDialog wait=dialog("正在核对下载内容…").setCancelable(false).show();
        removalDialog=wait;
        MediaCache.maintenance.execute(()->{
            try{
                DownloadRemoval plan=subset==null?DownloadRemoval.inspect(media):DownloadRemoval.selected(media,subset);
                runOnUiThread(()->{
                    if(isDestroyed()||isFinishing()){finishRemoval();return;}
                    wait.dismiss();
                    if(plan.empty()){finishRemoval();toast("没有可确认的下载内容");return;}
                    String size=android.text.format.Formatter.formatFileSize(this,plan.bytes);
                    AlertDialog prompt=dialog(subset==null?"删除所有下载内容？":"删除选中的 "+subset.size()+" 项？").setMessage(plan.counts()
                        +"\n预计清理 App 缓存 "+size+(subset==null?"。同时清空最近保存记录，未导出的内容也会删除。":"。仅移除所选记录，未导出的内容也会删除。")
                        +"\n\n无法确认来源的相册文件将保留。删除后可能无法恢复。")
                        .setNegativeButton("取消",null)
                        .setPositiveButton("确认删除",(d,i)->{
                            if(!canRemove()){toast("请先完成下载或分享");return;}
                            ((AlertDialog)d).setOnDismissListener(null);
                            performRemoval(plan);
                        }).create();
                    prompt.setOnDismissListener(d->finishRemoval());
                    removalDialog=prompt;prompt.show();
                    prompt.getButton(AlertDialog.BUTTON_POSITIVE).setTextColor(dark?0xffff8585:0xffc42430);
                });
            }catch(Exception error){
                runOnUiThread(()->{
                    db.fail("核对相册失败 · "+error.getClass().getSimpleName(),"","");
                    if(!isDestroyed()&&!isFinishing()){wait.dismiss();toast("无法核对相册，未删除任何内容");}
                    finishRemoval();
                });
            }
        });
    }
    private void performRemoval(DownloadRemoval plan){
        AlertDialog wait=dialog("正在删除下载内容…").setCancelable(false).show();
        removalDialog=wait;
        MediaCache.maintenance.execute(()->{
            String result=plan.remove(media);
            runOnUiThread(()->{
                finishRemoval();
                if(isDestroyed()||isFinishing())return;
                wait.dismiss();
                selected.clear();queue.clear();Transfer.status="";
                show(plan.selection==null?"主页":"分享");
                dialog("删除结果").setMessage(result).setPositiveButton("好",null).show();
            });
        });
    }
    void option(String name,String detail,Runnable run){
        LinearLayout l=row();l.setBackground(shape(card,14));l.setPadding(dp(16),dp(5),dp(14),dp(5));l.setMinimumHeight(dp(54));
        l.addView(label(name,16,ink,false),new LinearLayout.LayoutParams(0,-2,1));
        l.addView(label(detail+"  ›",15,accent,false));click(l,run);add(l,9);
    }
    void toggle(String name,String key){
        Switch s=new Switch(this);s.setText(name);s.setTextSize(16);s.setTextColor(ink);s.setChecked(db.on(key));
        s.setBackground(shape(card,14));s.setMinHeight(dp(54));s.setPadding(dp(16),0,dp(14),0);
        s.setTrackTintList(new android.content.res.ColorStateList(new int[][]{{android.R.attr.state_checked},{}},new int[]{accent,0x55888888}));
        s.setThumbTintList(android.content.res.ColorStateList.valueOf(Color.WHITE));
        s.setOnCheckedChangeListener((b,value)->{
            db.p.edit().putBoolean(key,value).apply();
        });add(s,9);
    }
    void permission(){
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission("android.permission.POST_NOTIFICATIONS")!=0)
            requestPermissions(new String[]{"android.permission.POST_NOTIFICATIONS"},5);
    }
    void chooseTheme(){
        int current=toneIndex();
        option("主题色",tones[current],()->{
            ArrayAdapter<String> adapter=new ArrayAdapter<String>(this,android.R.layout.simple_list_item_1,tones){
                @Override public View getView(int position,View recycled,ViewGroup parent){
                    TextView text=(TextView)super.getView(position,recycled,parent);
                    text.setTextColor(ink);
                    text.setText(tones[position]+(position==current?"   ✓":""));
                    GradientDrawable dot=shape(palette[position],13);
                    dot.setSize(dp(24),dp(24));
                    text.setCompoundDrawablesRelativeWithIntrinsicBounds(dot,null,null,null);
                    text.setCompoundDrawablePadding(dp(14));
                    return text;
                }
            };
            dialog("主题色").setAdapter(adapter,(dlg,i)->{
                db.p.edit().putInt("tone",i).apply();
                show(page);
            }).show();
        });
    }
    void pick(String name,String key,String[] values){
        int current=db.p.getInt(key,0);
        option(name,values[current],()->dialog(name).setSingleChoiceItems(values,current,(d,i)->{
            db.p.edit().putInt(key,i).apply();d.dismiss();show(page);
        }).show());
    }
    AlertDialog.Builder dialog(String s){return new AlertDialog.Builder(this,dark?android.R.style.Theme_Material_Dialog_Alert:android.R.style.Theme_Material_Light_Dialog_Alert).setTitle(s);}
    void measureCache(boolean clear){
        TextView label=usage;
        MediaCache.maintenance.execute(()->{
            long bytes=media.sweep(clear,clear,System.currentTimeMillis());
            runOnUiThread(()->{
                if(isDestroyed())return;
                if(label!=null&&label==usage)label.setText(String.format(Locale.CHINA,"缓存占用   %.2f MB",bytes/1_000_000.0));
                if(clear){
                    toast(bytes==0?"记录与缓存已清除":"记录已清除，部分缓存未能清除，请重试");
                    if(page.equals("最近保存")||page.equals("主页")&&!loading)show(page);
                }
            });
        });
    }
    void confirmCache(){
        dialog("清除记录与缓存？").setMessage("将删除最近保存的记录、预览图和缓存文件。未导出的内容需重新下载。系统相册和下载队列不受影响。")
            .setNegativeButton("取消",null).setPositiveButton("确认清除",(d,i)->{
                if(loading||Transfer.busy||preparingShare||movieShare!=null){toast("请等保存或分享准备完成");return;}
                measureCache(true);
            }).show();
    }
    void cacheSettings(){
        toggle("显示最近保存","history");
        String[] labels={"30 天","15 天","7 天"};
        option("缓存保留时间",media.days()+" 天",()->{
            int current=media.days()==30?0:media.days()==7?2:1;
            dialog("缓存保留时间").setSingleChoiceItems(labels,current,(d,i)->{
                d.dismiss();
                int days=MediaCache.CHOICES[i];
                Runnable apply=()->{db.p.edit().putInt("cacheDays",days).apply();show(page);};
                if(days<media.days())dialog("缩短保留时间？").setMessage("将立即清理超过 "+days+" 天的缓存，未导出的内容需重新下载。")
                    .setNegativeButton("取消",null).setPositiveButton("继续",(a,b)->apply.run()).show();
                else apply.run();
            }).show();
        });
        option("缓存上限",media.limitGB()+" GB",()->{
            int current=media.limitGB()==10?2:media.limitGB()==5?1:0;
            dialog("缓存上限").setSingleChoiceItems(new String[]{"1 GB","5 GB","10 GB"},current,(d,i)->{
                d.dismiss();
                int limit=MediaCache.LIMITS[i];
                Runnable apply=()->{db.p.edit().putInt("cacheGB",limit).apply();show(page);};
                if(limit<media.limitGB())dialog("降低缓存上限？").setMessage("超过 "+limit+" GB 时将立即清除最早保存的缓存。未导出的内容需重新下载。")
                    .setNegativeButton("取消",null).setPositiveButton("继续",(a,b)->apply.run()).show();
                else apply.run();
            }).show();
        });
        usage=label("缓存占用   计算中…",15,sub,true);add(usage,18);
        measureCache(false);
        option("清除记录与缓存","",this::confirmCache);
        note("下载内容会保留在 App。要手动导出，请在分享页选中作品，点「保存到本地」。到期或清除后需重新下载。分享临时文件单独清理。");
        note("首页最多显示 12 组，全部记录不限制作品数量。缓存超出上限时先清理最早保存的副本。关闭显示只隐藏首页预览。");
    }
    void clear(String name,String key){
        option(name,"",()->dialog(name).setMessage("清除本机记录，不影响相册和防重复记录。").setNegativeButton("取消",null)
            .setPositiveButton("清除",(d,i)->{db.p.edit().remove(key).apply();if(key.equals("errors"))Report.export(db);show(page);}).show());
    }
    void settings(String name){
        switch(name){
            case "保存设置":
                toggle("图片和视频自动存入手机相册","autoAlbumVideos");
                note("开启后，下载或重新下载时会检查相册，只补存缺少的图片和视频。关闭后仅存入 App。已有缓存可在分享页手动保存。");
                toggle("额外保存实况合集视频","liveMovie");
                note("开启动态片段后，至少两张小红书实况会按顺序额外生成一条静音合集视频。");
                toggle("同时保存动态片段","motion");toggle("优先合成动态照片","pair");
                note("作品提供配对视频时尝试生成通用动态照片，并单独保存视频。相册不支持时可播放视频。关闭动态片段后不会合成。");break;
            case "外观":
                pick("显示模式","mode",modes);chooseTheme();break;
            case "最近保存":
                cacheSettings();break;
            case "故障记录":
                toggle("自动记录失败","logs");JSONArray logs=db.array("errors");
                note("汇总包含作品链接、网页检测结果、重试域名、状态码和耗时，不含媒体请求路径或签名。分享前请检查内容。");
                option("导出故障汇总",logs.length()+" 条",()->{
                    try{startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT).setType("text/plain").putExtra(Intent.EXTRA_TITLE,"DouCun.txt"),9);}
                    catch(Exception e){toast("没有可用的文件管理器");}
                });
                option("分享故障汇总","",()->{
                    try{startActivity(Intent.createChooser(new Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT,Report.text(db)),"分享故障汇总"));}
                    catch(Exception e){toast("无法打开分享菜单");}
                });
                boolean connected=db.p.contains("tree");
                option(connected?"更换自动导出文件夹":"选择自动导出文件夹","",()->{
                    try{startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(3|Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION),10);}
                    catch(Exception e){toast("系统不支持选择文件夹");}
                });
                if(connected){
                    option("立即更新汇总","",()->{Report.export(db);toast("正在更新汇总");});
                    option("停止自动导出","",()->{disconnect();show(page);});
                    note(db.p.getString("exportState","已连接")+" · 文件夹中的已有文件将保留。");
                }
                clear("清空故障记录","errors");for(int i=0;i<logs.length();i++)note(logs.optString(i)).setTextIsSelectable(true);break;
            default:
                option("设置软件权限","",()->startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,Uri.parse("package:"+getPackageName()))));
                note("请允许通知和所需的剪贴板访问。保存本应用创建的照片和视频无需读取整个相册。");
                option("清除网页会话","",()->{CookieManager.getInstance().removeAllCookies(null);WebStorage.getInstance().deleteAllData();toast("已清除网页会话");});
                note("仅在前台检查抖音或小红书分享链接。网页在本机解析，媒体直接从作品来源下载。未完成任务的下载地址保存在应用私有空间，完成或放弃后清除。最近保存使用本机缓存，旧记录可通过原相册地址读取。仅保存有权使用的公开内容。");
        }
    }
    void save(){
        if(removing)return;
        if(input==null||choosingDuplicate)return;
        if(loading||Transfer.busy||pending()&&!refreshing){
            String pasted=Parser.link(loading||input.length()==0?clipboard():input.getText().toString());
            if(pasted!=null&&enqueue(pasted)){
                if(!loading)input.setText("");
                host.post(this::drain);
            }else if(pending()&&!Transfer.busy&&!loading)recovery();
            else toast("请复制另一条抖音或小红书作品链接");
            return;
        }
        if(input.length()==0){
            String pasted=Parser.link(clipboard());
            if(pasted!=null)input.setText(pasted);
        }
        String link=Parser.link(input.getText().toString());
        if(link==null){toast("请粘贴一条抖音或小红书作品链接");return;}
        resolvePage(link,true);
    }
    // The automatic download path never needs a home screen input field.
    void resolvePage(String link,boolean manual){
        if(!Parser.allowed(link,false))return;
        pageTrace.reset();manualPage=manual;
        lastClip=link;warning="";Transfer.status="";loading=true;
        source=link;
        original=refreshing?db.p.getString("original",link):Parser.logLink(link);
        failed=false;pageAttempts=1;snapshot=null;expected=Parser.work(link);route="分享页";httpStatus=0;
        if(input!=null){input.setEnabled(false);progress.setTextSize(16);progress.setMinHeight(dp(46));}
        resolving("正在解析作品   取消");
        loadPage(link);
    }
    void loadPage(String link){
        int token=++epoch;
        try{
            web=new WebView(this);WebSettings settings=web.getSettings();
            if(refreshing)settings.setCacheMode(WebSettings.LOAD_NO_CACHE);
            if(!Parser.xhs(link))settings.setUserAgentString(PublicPage.MOBILE);
            settings.setJavaScriptEnabled(true);settings.setDomStorageEnabled(true);
            settings.setAllowFileAccess(false);settings.setAllowContentAccess(false);
            settings.setMediaPlaybackRequiresUserGesture(true);
            host.addView(web,0,new FrameLayout.LayoutParams(-1,-1));web.setAlpha(0);
            boolean early=WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT);
            if(early)
                WebViewCompat.addDocumentStartJavaScript(web,script("MediaCapture.js"),new HashSet<>(Arrays.asList("https://*.douyin.com","https://*.iesdouyin.com","https://iesdouyin.com")));
            String probe=script("VideoProbe.js");
            web.setWebViewClient(new WebViewClient(){
                public boolean shouldOverrideUrlLoading(WebView view,WebResourceRequest r){
                    if(Parser.allowed(r.getUrl().toString(),false))return false;
                    String host=r.getUrl().getHost();
                    if(r.isForMainFrame()&&Parser.xhs(link)&&host!=null&&
                            (host.equals("xiaohongshu.com")||host.endsWith(".xiaohongshu.com")))
                        view.post(()->{if(web==view)failure("小红书页面不可用或需要验证，请确认笔记可访问后重新分享");});
                    return true;
                }
                public void onPageStarted(WebView v,String url,Bitmap icon){
                    if(web!=v)return;
                    if(!Parser.allowed(url,false)){v.stopLoading();return;}
                    String found=Parser.work(url);
                    if(!found.isEmpty()&&!expected.isEmpty()&&!expected.equals(found)){v.stopLoading();return;}
                    if(!found.isEmpty()){expected=found;source=url;}
                    if(!early)try{v.evaluateJavascript(script("MediaCapture.js"),null);}catch(Exception ignored){}
                }
            });
            if(Parser.xhs(link)){browse(link,probe);return;}
            String extract=script("Snapshot.js");
            reader=new Thread(()->{
                PublicPage page=new PublicPage(link,db);
                try{page.fetch();}catch(Exception ignored){}
                runOnUiThread(()->{
                    if(token!=epoch)return;
                    httpStatus=page.status;
                    String id=Parser.work(page.url);
                    if(!expected.isEmpty()&&!id.isEmpty()&&!id.equals(expected)){failure("作品编号发生变化");return;}
                    if(!id.isEmpty())expected=id;
                    source=id.isEmpty()?link:page.url;
                    if(page.html.isEmpty()){browse(source,probe);return;}
                    String js="("+extract+")("+JSONObject.quote(page.html)+","+JSONObject.quote(source)+
                        ",(window,document,location)=>"+probe+")";
                    web.evaluateJavascript(js,value->{
                        if(token!=epoch)return;
                        try{
                            JSONObject r=new JSONObject(value);
                            if(db.on("logs"))pageTrace.page(r,0);
                            JSONArray items=Parser.plan(r,db.on("motion"));
                            if(items.length()>0&&source.equals(r.optString("page"))&&(!autoRenew||replacement(r,items).length()>0)){
                                if(!r.optBoolean("hasStructuredImages")||!db.on("motion")){
                                    accept(r,items);return;
                                }
                                snapshot=r;
                            }
                        }catch(JSONException ignored){}
                        browse(source,probe);
                    });
                });
            },"DouCunPage");
            reader.start();
            host.postDelayed(()->{if(token==epoch){reader.interrupt();browse(link,probe);}},10500);
        }catch(Exception e){failure("无法加载解析组件，请更新 Android 系统 WebView");}
    }
    String script(String name)throws IOException{
        try(InputStream in=getAssets().open(name);ByteArrayOutputStream out=new ByteArrayOutputStream()){
            byte[] b=new byte[8192];int n;while((n=in.read(b))!=-1)out.write(b,0,n);
            return out.toString("UTF-8");
        }
    }
    void browse(String url,String probe){
        int token=++epoch;
        web.loadUrl(url);
        host.postDelayed(()->poll(token,url,probe,0,null),1200);
        host.postDelayed(()->{if(token==epoch)finishPage(url,probe,"网页加载超时");},16000);
    }
    void accept(JSONObject r,JSONArray tasks){
        String url=r.optString("page"),key=Parser.work(url);
        warning=r.optString("diagnostic","");
        closeWeb();
        if(autoRenew){
            JSONArray newer=replacement(r,tasks);
            if(newer.length()==0){failure("未找到同一作品的新播放地址");return;}
            autoRenew=false;refreshing=false;
            start(newer,key,PublicPage.MOBILE,url,Transfer.videoAttempts);return;
        }
        if(refreshing){
            refreshing=false;
            JSONArray old=db.array("todo");
            String work=db.p.getString("work","");
            if((albumRecovery||!key.isEmpty())&&!work.equals(key)){failure("作品编号发生变化");return;}
            JSONArray renewed=new JSONArray();
            for(int i=0;i<old.length();i++){
                JSONObject item=old.optJSONObject(i);
                JSONObject fresh=Tasks.select(tasks,item.optString("id")).optJSONObject(0);
                if(albumRecovery&&fresh!=null){
                    try{fresh.put("retriedAlbum",true);}catch(JSONException invalid){failure("刷新失败");return;}
                }
                renewed.put(fresh==null?item:fresh);
            }
            albumRecovery=false;start(renewed,work,PublicPage.MOBILE,url);return;
        }
        prepare(tasks,key.isEmpty()?Integer.toHexString(lastClip.hashCode()):key,PublicPage.MOBILE,url);
    }
    static final int PAGE_LIMIT=6;
    static final long PAGE_DELAY_MS=1500;
    void finishPage(String url,String probe,String message){
        String target=!expected.isEmpty()&&expected.equals(Parser.work(source))?source:url;
        String next=Parser.xhs(target)?target:Parser.inspectionPage(target);
        if(message.contains("已删除")||message.contains("作品不存在")||message.contains("暂无权限观看")||message.contains("安全验证")||message.contains("验证码")){
            autoRenew=false;failure(message.contains("验证")?"请回原平台完成验证":"作品已删除或不可访问");return;
        }
        if(pageAttempts<PAGE_LIMIT&&resumed&&next!=null&&Parser.allowed(next,false)&&Parser.work(next).equals(expected)){
            int token=++epoch;
            resolving("正在等待重新解析 "+(pageAttempts+1)+"/"+PAGE_LIMIT+"   取消");
            host.postDelayed(()->{
                if(token!=epoch||!loading)return;
                if(!resumed){finishPage(url,probe,message);return;}
                pageAttempts++;route="作品页";
                resolving("正在自动重新解析 "+pageAttempts+"/"+PAGE_LIMIT+"   取消");
                if(web!=null)web.getSettings().setCacheMode(WebSettings.LOAD_NO_CACHE);
                browse(next,probe);
            },PAGE_DELAY_MS);
            return;
        }
        if(snapshot!=null)try{accept(snapshot,Parser.plan(snapshot,db.on("motion")));return;}catch(JSONException ignored){}
        failure(message);
    }
    void poll(int token,String link,String script,int round,String previous){
        if(token!=epoch)return;
        web.evaluateJavascript(script,s->{
            if(token!=epoch)return;
            String message="网页解析未返回有效结果，请重试";
            String confirmed=null;
            try{
                JSONObject r=new JSONObject(s);
                String url=r.getString("page"),key=Parser.work(url);
                if(!Parser.allowed(url,false)||!url.equals(web.getUrl())||(!expected.isEmpty()&&!expected.equals(key)))throw new JSONException("page");
                if(db.on("motion"))Parser.supplementMotion(r,snapshot);
                if(db.on("logs"))pageTrace.page(r,round+1);
                JSONArray tasks=Parser.plan(r,db.on("motion"));
                String hint=r.optString("diagnostic","");
                if(!hint.isEmpty()&&hint.length()<400)message=hint;
                boolean usable=tasks.length()>0 && (!autoRenew||replacement(r,tasks).length()>0);
                if(autoRenew&&tasks.length()>0&&!usable)message="未取得同一作品的新播放地址";
                if(usable&&!autoRenew&&!refreshing&&snapshot==null&&hint.isEmpty())
                    confirmed=Tasks.stableVideo(r,tasks,expected);
                boolean early=round==1&&confirmed!=null&&confirmed.equals(previous);
                if(usable && (early||round>=2) && (round>=9||(!r.optBoolean("workResponsePending")&&hint.isEmpty()))){
                    if(snapshot!=null && !r.optBoolean("hasStructuredImages"))accept(snapshot,Parser.plan(snapshot,db.on("motion")));
                    else accept(r,tasks);
                    return;
                }
                if(tasks.length()==0&&!r.optBoolean("workResponsePending")&&round>=3&&hint.contains("页面当前显示")){
                    finishPage(url,script,hint);return;
                }
            }catch(Exception ignored){}
            String last=confirmed;
            if(round>=11)finishPage(link,script,message);else host.postDelayed(()->poll(token,link,script,round+1,last),950);
        });
    }
    void closeWeb(){
        epoch++;loading=false;snapshot=null;if(reader!=null){reader.interrupt();reader=null;}if(input!=null)input.setEnabled(true);
        if(web!=null){host.removeView(web);web.stopLoading();web.destroy();web=null;}
    }
    void failure(String reason){
        boolean renewing=autoRenew;
        closeWeb();albumRecovery=false;autoRenew=false;refreshing=false;failed=true;
        db.fail((Parser.xhs(source)?"小红书 · ":"抖音 · ")+(renewing?"视频下载失败后自动刷新 · ":"")+route+" · 初始 HTTP "+(httpStatus==0?"无响应":httpStatus)+" · "+reason+" · 网页轮次 "+pageAttempts+pageTrace.summary(),source,original);
        if(renewing&&Transfer.videoAttempts>0&&Transfer.videoAttempts<Parser.MAX_ATTEMPTS&&!Transfer.stop){
            JSONArray old=db.array("todo");
            String work=db.p.getString("work",""),page=db.p.getString("source","");
            if(old.length()==1&&old.optJSONObject(0)!=null&&old.optJSONObject(0).optBoolean("standalone")
                    &&!work.isEmpty()&&work.equals(Parser.work(page))){
                try{
                    JSONObject originalTask=old.getJSONObject(0);
                    JSONArray mirrors=Parser.remainingRoutes(originalTask);
                    if(mirrors.length()==0)throw new JSONException("no usable source");
                    originalTask.put("urls",mirrors).put("renewed",true);
                    failed=false;
                    start(old,work,PublicPage.MOBILE,page,Transfer.videoAttempts);
                    return;
                }catch(JSONException ignored){}
            }
        }
        if(input!=null)progress.setTextSize(14);
        String message=renewing?"视频下载失败，未取得新播放地址":reason.length()>36?"暂未取得媒体地址":reason;
        Transfer.status=message+" · 点击重试";displayStatus(Transfer.status);
        if(!pending())finishPageTask(true);
        else if(downloads.count()>0)host.post(this::drain);
    }
    void prepare(JSONArray tasks,String key,String ua,String url){
        HashSet<String> known=new HashSet<>();JSONArray old=db.array("recent"),fresh=new JSONArray();
        JSONObject movie=db.on("liveMovie")?Tasks.compilation(tasks,key):null;
        if(movie!=null)tasks.put(movie);
        Set<String> originals=new HashSet<>();
        for(int i=0;i<tasks.length();i++){
            JSONObject task=tasks.optJSONObject(i);
            JSONArray urls=task.optJSONArray("urls");
            if(urls!=null&&Parser.originalPhoto(urls.optString(0)))originals.add(task.optString("id"));
        }
        Set<String> oldCovers=new HashSet<>();
        for(int i=0;i<old.length();i++){
            JSONObject group=old.optJSONObject(i);
            if(!key.equals(group.optString("work")))continue;
            JSONArray items=group.optJSONArray("items");
            for(int n=0;n<items.length();n++){
                JSONObject item=items.optJSONObject(n);
                if(media.find(item,System.currentTimeMillis())!=null){
                    String id=item.optString("id");
                    if(movie!=null&&Tasks.MOVIE.equals(id)&&!movie.optString("edition").equals(item.optString("edition")))continue;
                    if(originals.contains(id)&&!item.optBoolean("framePoster")&&!"original".equals(item.optString("edition"))&&!"live-original".equals(item.optString("edition")))continue;
                    known.add(key+"."+id);
                    if(key.startsWith("xhs-")&&db.on("pair")&&id.endsWith("p")&&Parser.refreshPoster(
                            originals.contains(id),item.optBoolean("framePoster"),item.optString("edition")))
                        oldCovers.add(id.substring(0,id.length()-1));
                }
            }
            break;
        }
        // Only refresh legacy covers when the same slot still has its paired clip.
        for(int i=1;i<tasks.length()&&!oldCovers.isEmpty();i++){
            String id=tasks.optJSONObject(i).optString("id");
            if(!id.endsWith("m"))continue;
            String slot=id.substring(0,id.length()-1);
            if(oldCovers.contains(slot)&&(slot+"p").equals(tasks.optJSONObject(i-1).optString("id"))){
                known.remove(key+"."+slot+"p");
                known.remove(key+"."+id);
            }
        }
        for(int i=0;i<tasks.length();i++)if(!known.contains(key+"."+tasks.optJSONObject(i).optString("id")))fresh.put(tasks.opt(i));
        displayStatus("");
        if(!queuedPage&&fresh.length()<tasks.length()){
            choosingDuplicate=true;
            dialog("已有保存记录").setMessage("有 "+(tasks.length()-fresh.length())+" 项曾经保存过。")
                .setPositiveButton("重新保存全部",(d,i)->start(tasks,key,ua,url))
                .setNeutralButton("仅保存缺少项",(d,i)->start(fresh,key,ua,url)).setNegativeButton("取消",null)
                .setOnDismissListener(d->{choosingDuplicate=false;host.post(this::drain);}).show();
        }else start(fresh,key,ua,url);
    }
    void start(JSONArray plan,String key,String ua,String url){
        start(plan,key,ua,url,0);
    }
    void start(JSONArray plan,String key,String ua,String url,int used){
        if(plan.length()==0){displayStatus("已跳过重复项目");finishPageTask(false);return;}
        if(!db.p.getBoolean("asked",false)){db.p.edit().putBoolean("asked",true).apply();permission();}
        retry=lastClip;
        if(manualPage){
            if(input!=null)input.setText("");
            draft="";
        }
        Transfer.pageReport=db.on("logs")?" · 初始 HTTP "+httpStatus+" · 网页轮次 "+pageAttempts+pageTrace.summary():"";
        wasBusy=true;Transfer.begin(this,plan,key,ua,url,original,null,used);
        finishPageTask(false);
    }
    GridLayout grid(LinearLayout parent){GridLayout g=new GridLayout(this);g.setColumnCount(3);g.setUseDefaultMargins(false);
        if(parent==body)add(g,6);else parent.addView(g,-1,-2);
        ((ScrollView)body.getParent()).setOnScrollChangeListener((v,x,y,ox,oy)->{
            for(int j=0;j<g.getChildCount();j++){
                ImageView im=(ImageView)((FrameLayout)g.getChildAt(j)).getChildAt(0);
                thumbnail(im,((Thumb)im).source);
            }
        });
        return g;}
    boolean selecting;
    TextView modeButton;
    ImageButton galleryLeft;
    LinearLayout galleryFooter;
    void openGallery(boolean select){
        if(db.array("recent").length()==0){toast("保存作品后即可分享");return;}
        selecting=select;
        selected.clear();queue.clear();
        show("分享");
    }
    void toggleSelectionMode(){
        if(preparingShare||movieShare!=null||awaiting)return;
        ((GalleryScroll)body.getParent()).resetSwipe();
        selecting=!selecting;
        selected.clear();queue.clear();
        modeButton.setText(selecting?"取消":"选择");
        galleryFooter.setVisibility(selecting?View.VISIBLE:View.GONE);
        body.setPadding(body.getPaddingLeft(),body.getPaddingTop(),body.getPaddingRight(),
                selecting?galleryFooter.getHeight()+dp(8):dp(24));
        mark();
    }
    TextView count,albumHint;
    ImageButton send,saveLocal,deleteLocal;
    Drawable glassCapsule(){
        int[] stops=dark?new int[]{0xdf56565c,0xb727272d,0xca38383f}:new int[]{0xe6ffffff,0xbdececf0,0xdafafafa};
        GradientDrawable glass=new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,stops);
        glass.setCornerRadius(dp(26));
        glass.setStroke(dp(1),dark?0x60ffffff:0xbfffffff);
        return glass;
    }
    ImageButton iconAction(String name,int icon,int tint,Runnable run){
        ImageButton button=new ImageButton(this);
        button.setImageResource(icon);
        button.setColorFilter(tint);
        button.setContentDescription(name);
        button.setScaleType(ImageView.ScaleType.CENTER);
        button.setPadding(0,0,0,0);
        button.setBackground(glassCapsule());
        button.setElevation(dp(3));
        button.setOnClickListener(v->run.run());
        button.setForeground(new RippleDrawable(android.content.res.ColorStateList.valueOf(0x25888888),null,shape(Color.WHITE,26)));
        return button;
    }
    Map<Uri,TextView> marks=new HashMap<>();
    void mark(){
        int n=selected.size();
        count.setText(!selecting?"最近保存":n==0?"分享":"已选 "+n+" 项");send.setEnabled(n>0);send.setImageAlpha(n==0?100:255);
        boolean canSave=n>0&&selected.values().stream().allMatch(o->o.has("cache"));
        if(albumHint!=null)albumHint.setVisibility(n>0&&!canSave?View.VISIBLE:View.GONE);
        deleteLocal.setEnabled(n>0);deleteLocal.setImageAlpha(n>0?255:100);
        saveLocal.setEnabled(canSave);saveLocal.setImageAlpha(canSave?255:100);
        // During a swipe only redraw badges whose selection or rank changed.
        for(Map.Entry<Uri,TextView> entry:marks.entrySet()){
            TextView t=entry.getValue();
            t.setVisibility(selecting?View.VISIBLE:View.GONE);
            if(!selected.containsKey(entry.getKey())&&(t.length()>0||t.getBackground()==null)){
                t.setText("");t.setBackground(circle(0x33000000));
            }
        }
        int i=0;
        for(Uri key:selected.keySet()){
            i++;TextView t=marks.get(key);
            if(t!=null&&!String.valueOf(i).contentEquals(t.getText())){
                t.setText(String.valueOf(i));t.setBackground(circle(themeColor));t.setTextColor(themeInk);
            }
        }
    }
    GradientDrawable circle(int color){GradientDrawable d=shape(color,16);d.setStroke(dp(2),Color.WHITE);return d;}
    // Decide direction before ScrollView intercepts. Once horizontal, cancel the
    // child's pending click/long press and keep ownership across rows.
    final class GalleryScroll extends ScrollView {
        GridLayout grid;
        final int slop=ViewConfiguration.get(Main.this).getScaledTouchSlop();
        final LinkedHashMap<Uri,JSONObject> original=new LinkedHashMap<>();
        float downX,downY,x,y;
        int anchor=-1,last=-1;
        boolean dragging;
        GalleryScroll(){super(Main.this);}

        int hit(float x,float y){
            if(grid==null)return -1;
            int gx=(int)x-body.getLeft()-grid.getLeft();
            int gy=(int)y+getScrollY()-body.getTop()-grid.getTop();
            Rect bounds=new Rect();
            for(int i=0;i<grid.getChildCount();i++){
                grid.getChildAt(i).getHitRect(bounds);
                if(bounds.contains(gx,gy))return i;
            }
            return -1;
        }
        Thumb tile(int i){return (Thumb)((FrameLayout)grid.getChildAt(i)).getChildAt(0);}
        void apply(int end){
            if(end<0||end==last)return;
            last=end;
            boolean remove=original.containsKey(tile(anchor).source);
            selected.clear();selected.putAll(original);
            for(int i=anchor;;i+=end>anchor?1:-1){
                Thumb t=tile(i);
                if(!expired(t.item)){
                    if(remove)selected.remove(t.source);
                    else selected.putIfAbsent(t.source,t.item);
                }
                if(i==end)break;
            }
            mark();
        }
        void resetSwipe(){
            removeCallbacks(edge);
            anchor=last=-1;dragging=false;original.clear();
        }
        @Override protected void onDetachedFromWindow(){resetSwipe();super.onDetachedFromWindow();}
        final Runnable edge=new Runnable(){
            public void run(){
                if(!dragging)return;
                int band=dp(44);
                float distance=Math.min(0,y-band)+Math.max(0,y-getHeight()+band);
                if(distance==0)return;
                int step=Math.round(Math.max(-band,Math.min(band,distance))/5);
                if(step==0||!canScrollVertically(step))return;
                scrollBy(0,step);
                apply(hit(x,Math.max(dp(8),Math.min(getHeight()-dp(8),y))));
                postOnAnimation(this);
            }
        };
        @Override public boolean dispatchTouchEvent(MotionEvent event){
            if(!selecting)return super.dispatchTouchEvent(event);
            int action=event.getActionMasked();
            x=event.getX();y=event.getY();
            if(action==MotionEvent.ACTION_DOWN){
                resetSwipe();downX=x;downY=y;
                anchor=hit(x,y);
                if(anchor>=0&&expired(tile(anchor).item))anchor=-1;
            }
            if(dragging){
                if(action==MotionEvent.ACTION_MOVE||action==MotionEvent.ACTION_UP)apply(hit(x,y));
                removeCallbacks(edge);
                if(action==MotionEvent.ACTION_MOVE)postOnAnimation(edge);
                else resetSwipe();
                return true;
            }
            if(event.getPointerCount()>1)anchor=-1;
            if(anchor>=0&&action==MotionEvent.ACTION_MOVE){
                float dx=Math.abs(x-downX),dy=Math.abs(y-downY);
                if(event.getEventTime()-event.getDownTime()>=ViewConfiguration.getLongPressTimeout()
                        ||(dy>=dx&&dy>slop))anchor=-1;
                else if(dx>slop&&dx>dy){
                    MotionEvent cancel=MotionEvent.obtain(event);
                    cancel.setAction(MotionEvent.ACTION_CANCEL);
                    super.dispatchTouchEvent(cancel);cancel.recycle();
                    dragging=true;original.putAll(selected);buzz();
                    int end=hit(x,y);apply(end<0?anchor:end);
                    postOnAnimation(edge);
                    return true;
                }
            }
            return super.dispatchTouchEvent(event);
        }
    }

    JSONArray galleryItems;
    Future<?> galleryScan;
    static long savedTime(JSONObject item){
        return item.optLong("savedAt",item.optLong("cachedAt"));
    }
    static boolean liveRecord(JSONObject item){
        return item.optBoolean("framePoster")||"live-original".equals(item.optString("edition"));
    }
    boolean matchesMedia(JSONObject item,int kind)throws IOException{
        if(kind==0)return true;
        boolean video=item.optBoolean("video");
        if(kind==1)return video;
        if(kind!=4&&video)return false;
        File file=media.find(item,System.currentTimeMillis());
        if(kind==4)return file!=null&&item.optString("uri").startsWith("doucun:")&&
                !media.alreadySaved(file,video,Collections.emptyList());
        boolean live=liveRecord(item)||(file!=null&&file.getName().endsWith(".jpg")&&Motion.isLive(file));
        return kind==3?live:!live;
    }
    void gallery(TextView title){
        count=title;marks.clear();
        String[] kinds={"全部","视频","图片","实况","仅本机"};
        HorizontalScrollView strip=new HorizontalScrollView(this);
        strip.setHorizontalScrollBarEnabled(false);
        LinearLayout tabs=row();strip.addView(tabs);
        LinearLayout toolbar=row();
        toolbar.addView(strip,new LinearLayout.LayoutParams(0,-2,1));
        TextView dateButton=label("日期 ▾",14,accent,true);
        dateButton.setGravity(Gravity.CENTER);dateButton.setPadding(dp(6),0,dp(6),0);
        toolbar.addView(dateButton,-2,dp(44));add(toolbar,0);
        TextView info=label("",13,sub,false);info.setGravity(Gravity.CENTER);add(info,4);
        GridLayout grid=grid(body);
        GalleryScroll scroll=(GalleryScroll)body.getParent();
        scroll.grid=grid;
        class Page implements Runnable {
            JSONArray source=db.array("recent"),recent=source;
            int group,index,kind,generation;
            String day="";
            String dayOf(JSONObject item,java.text.DateFormat format){
                long time=savedTime(item);
                return time>0?format.format(new Date(time)):"日期未知";
            }
            void dates(){
                TreeSet<String> days=new TreeSet<>(Collections.reverseOrder());
                java.text.DateFormat fmt=new java.text.SimpleDateFormat("yyyy-MM-dd",Locale.ROOT);
                for(int g=0;g<source.length();g++){
                    JSONArray items=source.optJSONObject(g).optJSONArray("items");
                    for(int n=0;n<items.length();n++)days.add(dayOf(items.optJSONObject(n),fmt));
                }
                ArrayList<String> choices=new ArrayList<>(days);choices.add(0,"全部日期");
                dialog("保存日期").setItems(choices.toArray(new String[0]),(d,n)->change(kind,n==0?"":choices.get(n)))
                    .setNegativeButton("取消",null).show();
            }
            void style(){
                for(int n=0;n<tabs.getChildCount();n++){
                    TextView t=(TextView)tabs.getChildAt(n);
                    boolean active=n==kind;
                    t.setSelected(active);t.setTextColor(active?accent:sub);
                    t.setBackground(shape(active?(accent&0xffffff)|0x22000000:Color.TRANSPARENT,18));
                }
                dateButton.setText(day.isEmpty()?"日期 ▾":day+" ▾");
                dateButton.setContentDescription(day.isEmpty()?"保存日期":"保存日期 "+day);
            }
            void change(int next,String date){
                if(preparingShare||movieShare!=null||awaiting)return;
                if(next==kind&&day.equals(date))return;
                selected.clear();queue.clear();kind=next;day=date;style();scroll.scrollTo(0,0);reload(0);
            }
            void reload(int shown){
                int token=++generation;
                if(galleryScan!=null)galleryScan.cancel(true);
                if(kind==0&&day.isEmpty()){display(source,shown,false);return;}
                JSONArray snapshot=source;
                int filter=kind;String date=day;
                Runnable scan=()->{
                    JSONArray result=new JSONArray();
                    java.text.DateFormat fmt=new java.text.SimpleDateFormat("yyyy-MM-dd",Locale.ROOT);
                    boolean incomplete=false;
                    for(int g=0;g<snapshot.length();g++){
                        JSONArray items=snapshot.optJSONObject(g).optJSONArray("items"),matches=new JSONArray();
                        for(int n=0;n<items.length();n++){
                            if(Thread.currentThread().isInterrupted())return;
                            JSONObject item=items.optJSONObject(n);
                            if(!date.isEmpty()&&!dayOf(item,fmt).equals(date))continue;
                            try{if(matchesMedia(item,filter))matches.put(item);}
                            catch(IOException|SecurityException e){incomplete=true;}
                        }
                        if(matches.length()>0)result.put(new JSONObject(Collections.singletonMap("items",matches)));
                    }
                    boolean partial=incomplete;
                    runOnUiThread(()->{
                        if(token==generation&&!isDestroyed()&&scroll==body.getParent())display(result,shown,partial);
                    });
                };
                if(kind<2){scan.run();return;}
                if(shown==0){
                    scroll.resetSwipe();grid.removeAllViews();marks.clear();mark();
                    more.setVisibility(View.GONE);info.setText("正在筛选…");info.setVisibility(View.VISIBLE);
                }
                galleryScan=thumbs.submit(scan);
            }
            void display(JSONArray result,int shown,boolean partial){
                galleryItems=recent=result;group=index=0;
                scroll.resetSwipe();grid.removeAllViews();marks.clear();
                if(!awaiting&&!preparingShare&&movieShare==null&&!selected.isEmpty()){
                    Set<Uri> visible=new HashSet<>();
                    for(int g=0;g<result.length();g++){
                        JSONArray items=result.optJSONObject(g).optJSONArray("items");
                        for(int n=0;n<items.length();n++){
                            JSONObject item=items.optJSONObject(n);
                            if(!expired(item))visible.add(Uri.parse(item.optString("uri")));
                        }
                    }
                    selected.keySet().retainAll(visible);
                }
                String hint=kind==4?"仅显示有缓存且未在可访问相册中找到的项目。":"";
                if(partial)hint+=" 部分文件无法核对。";
                if(result.length()==0)hint+=" 暂无符合条件的记录";
                info.setText(hint.trim());info.setVisibility(hint.isEmpty()?View.GONE:View.VISIBLE);
                do{run();}while(grid.getChildCount()<shown&&group<recent.length());
            }
            TextView more;
            public void run(){
                int remaining=60;
                while(group<recent.length()&&remaining>0){
                    JSONArray items=recent.optJSONObject(group).optJSONArray("items");
                    while(index<items.length()&&remaining>0){
                        cell(grid,items.optJSONObject(index++),null,marks);
                        remaining--;
                    }
                    if(index==items.length()){group++;index=0;}
                }
                more.setVisibility(group==recent.length()?View.GONE:View.VISIBLE);
                if(send!=null)mark();
            }
        }
        Page batch=new Page();
        click(dateButton,batch::dates);
        for(int n=0;n<kinds.length;n++){
            int k=n;
            TextView t=action(kinds[n],()->batch.change(k,batch.day));
            t.setTextSize(14);t.setPadding(dp(8),0,dp(8),0);
            tabs.addView(t,-2,dp(44));
        }
        batch.style();galleryItems=batch.source;
        refreshLocal=()->{if(batch.kind==4)batch.reload(grid.getChildCount());};
        refreshGallery=()->{
            JSONArray latest=db.array("recent");
            if(latest.toString().equals(batch.source.toString())&&batch.kind!=4)return;
            batch.source=latest;batch.reload(grid.getChildCount());
        };
        batch.more=action("加载更多",batch);add(batch.more,8);
        LinearLayout footer=column();footer.setPadding(dp(14),dp(8),dp(14),dp(12));footer.setClipChildren(false);footer.setClipToPadding(false);
        TextView hint=label("选中了旧版相册记录，重新下载后可导出",13,sub,false);hint.setGravity(Gravity.CENTER);
        albumHint=hint;hint.setBackground(glassCapsule());footer.addView(hint,-1,dp(30));
        send=iconAction("分享",R.drawable.share_action,ink,()->dialog("分享").setItems(new String[]{"分享原文件","分享到微信"},(d,i)->{
            ArrayList<Uri> list=new ArrayList<>(selected.keySet());
            if(list.size()==1)dispatch(list,i==1);
            else dialog(i==1?"分享到微信":"分享原文件").setMessage("部分应用只能接收一项，混合文件建议逐个分享。")
                .setPositiveButton("逐个分享",(a,b)->{queue.clear();queue.addAll(list);queueWx=i==1;step=0;next();})
                .setNeutralButton("一次分享全部",(a,b)->dispatch(list,i==1)).setNegativeButton("取消",null).show();
        }).show());
        saveLocal=iconAction("保存到本地",R.drawable.save_action,ink,this::saveSelection);
        LinearLayout actions=row();
        actions.addView(saveLocal,new LinearLayout.LayoutParams(0,dp(50),1));
        actions.addView(new Space(this),dp(10),1);
        deleteLocal=iconAction("删除",R.drawable.delete_action,dark?0xffffb2b7:0xff84232d,()->reviewRemoval(new HashSet<>(selected.keySet())));
        actions.addView(deleteLocal,new LinearLayout.LayoutParams(0,dp(50),1));
        actions.addView(new Space(this),dp(10),1);
        actions.addView(send,new LinearLayout.LayoutParams(0,dp(50),1));
        galleryFooter=footer;
        footer.setVisibility(selecting?View.VISIBLE:View.GONE);
        footer.addView(actions,-1,-2);
        batch.run();
        actions.setClipChildren(false);
        ((FrameLayout)scroll.getParent()).addView(footer,new FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM));
        footer.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,or,ob)->{
            int bottom=b-t+dp(8);
            if(bottom!=body.getPaddingBottom())body.setPadding(body.getPaddingLeft(),body.getPaddingTop(),body.getPaddingRight(),bottom);
        });
        mark();
    }
    void saveSelection(){
        if(preparingShare||movieShare!=null||selected.isEmpty())return;
        ArrayList<JSONObject> snapshot=new ArrayList<>(selected.values());
        preparingShare=true;
        AlertDialog wait=dialog("保存到本地").setMessage("正在检查相册中的 "+snapshot.size()+" 项…").setCancelable(false).show();
        MediaCache.maintenance.execute(()->{
            String message;int saved=-1;
            try{
                saved=media.saveToAlbum(snapshot);
                int existing=snapshot.size()-saved;
                message=saved==0?"系统相册里已有全部所选内容，无需重复保存。":
                    existing>0?"系统相册里已有 "+existing+" 项，已补存缺少的 "+saved+" 项。":"已保存到本地相册 "+saved+" 项";
            }
            catch(FileNotFoundException missing){message=missing.getMessage();}
            catch(Exception failed){
                db.fail("手动存入相册失败 · "+failed.getClass().getSimpleName()+" · 选择 "+snapshot.size()+" 项","","");
                message="无法检查或写入相册，请检查可用空间和权限后重试。";
            }
            String result=message;
            int count=saved;
            runOnUiThread(()->{
                preparingShare=false;if(isDestroyed()||isFinishing())return;
                wait.dismiss();
                if(count>=0&&refreshLocal!=null)refreshLocal.run();
                if(count==snapshot.size())toast(result);
                else dialog(count<=0?"保存失败":"已补存到相册").setMessage(result).setPositiveButton("好",null).show();
            });
        });
    }
    boolean expired(JSONObject item){
        return item.optString("uri").startsWith("doucun:")&&(!item.has("cache")||
            System.currentTimeMillis()-item.optLong("cachedAt")>=media.days()*MediaCache.DAY);
    }
    class Thumb extends ImageView {Uri source;JSONObject item; Thumb(Uri u,JSONObject data){super(Main.this);source=u;item=data;}}
    void cell(GridLayout grid,JSONObject item,JSONArray group,Map<Uri,TextView> checks){
        Uri uri=Uri.parse(item.optString("uri"));
        FrameLayout box=new FrameLayout(this);box.setBackground(shape(card,11));box.setClipToOutline(true);
        GridLayout.LayoutParams p=new GridLayout.LayoutParams();
        p.columnSpec=GridLayout.spec(GridLayout.UNDEFINED);
        int available=dp(getResources().getConfiguration().screenWidthDp)-body.getPaddingLeft()-body.getPaddingRight();
        View parent=(View)grid.getParent();
        if(parent!=body)available-=parent.getPaddingLeft()+parent.getPaddingRight();
        p.width=Math.max(1,available/3-2*dp(2));p.height=p.width*6/5;
        p.setMargins(dp(2),dp(2),dp(2),dp(2));grid.addView(box,p);
        Thumb image=new Thumb(uri,item);image.setScaleType(ImageView.ScaleType.CENTER_CROP);box.addView(image,-1,-1);
        box.setContentDescription((item.optBoolean("video")?"视频":"照片")+(group==null?"":"，共 "+group.length()+" 项"));
        
        if(expired(item)){
            TextView gone=label("缓存已过期\n请重新下载",13,sub,false);gone.setGravity(Gravity.CENTER);box.addView(gone,-1,-1);
            if(group!=null)click(box,()->openGallery(false));
            return;
        }
        image.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,oright,ob)->v.post(()->thumbnail(image,uri)));
        long secs=item.optLong("ms")/1000;
        if(group!=null&&group.length()>1||item.optBoolean("video")){
            TextView tag=label(group!=null&&group.length()>1?"  "+group.length()+" 项  ":String.format(Locale.CHINA,"  ▶ %d:%02d  ",secs/60,secs%60),12,Color.WHITE,true);
            tag.setBackground(shape(0x99000000,12));
            FrameLayout.LayoutParams f=new FrameLayout.LayoutParams(-2,dp(23),Gravity.END|Gravity.BOTTOM);
            f.setMargins(0,0,dp(5),dp(5));box.addView(tag,f);
        }
        if(checks!=null){
            TextView t=label("",13,Color.WHITE,true);t.setGravity(Gravity.CENTER);
            FrameLayout.LayoutParams f=new FrameLayout.LayoutParams(dp(26),dp(26),Gravity.END|Gravity.TOP);
            f.setMargins(0,dp(6),dp(6),0);box.addView(t,f);checks.put(uri,t);
        }
        click(box,()->{
            buzz();
            if(group!=null||!selecting)preview(uri,item);
            else{if(selected.remove(uri)==null)selected.put(uri,item);mark();}
        });
    }
    void thumbnail(ImageView image,Uri uri){
        if(isDestroyed()||!image.isAttachedToWindow()||expired(((Thumb)image).item))return;
        if(!image.getLocalVisibleRect(new Rect())){
            if(image.getTag()!=null){image.setImageDrawable(null);image.setTag(null);}
            return;
        }
        if(image.getTag()!=null)return;
        Object request=new Object();image.setTag(request);
        thumbs.submit(()->{
            if(isDestroyed())return;
            try{
                Bitmap bitmap=loadCover(uri,((Thumb)image).item);
                runOnUiThread(()->{if(image.getTag()==request&&image.isAttachedToWindow())image.setImageBitmap(bitmap);});
            }catch(Exception e){runOnUiThread(()->{if(image.getTag()==request)image.setImageResource(android.R.drawable.ic_menu_report_image);});}
        });
    }
    Bitmap loadCover(Uri uri,JSONObject item)throws Exception{
        Size size=new Size(320,380);
        File copy=media.find(item,System.currentTimeMillis());
        if(copy!=null)try{
            return item.optBoolean("video")?android.media.ThumbnailUtils.createVideoThumbnail(copy,size,null)
                :android.media.ThumbnailUtils.createImageThumbnail(copy,size,null);
        }catch(Exception ignored){}
        if("doucun".equals(uri.getScheme()))throw new FileNotFoundException();
        return getContentResolver().loadThumbnail(uri,size,null);
    }
    static AudioAttributes previewAudio(){
        return new AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build();
    }
    static int previewStep(float dx,float dy,float threshold){
        return Math.abs(dx)>=threshold&&Math.abs(dx)>Math.abs(dy)*1.5f?(dx<0?1:-1):0;
    }
    void preview(Uri uri,JSONObject item){
        new PreviewDialog(uri,item).show();
    }
    static boolean showsPreviewControls(JSONObject item){
        // Detached motion clips use the album slot followed by "m".
        return item.optBoolean("video")&&!item.optString("id").matches("[0-9]+m");
    }
    static boolean dismissPreview(float dx,float dy,float minimum,long elapsed){
        float distance=elapsed<240?minimum:minimum*1.6f;
        return Math.abs(dy)>=distance&&Math.abs(dy)>Math.abs(dx)*1.5f;
    }
    static int pageStep(int index,int count,float dx,float dy,float width,float minimum,long elapsed){
        float threshold=elapsed<240?minimum:Math.max(minimum,width*0.25f);
        int step=previewStep(dx,dy,threshold);
        return index+step<0||index+step>=count?0:step;
    }
    // Above the video and its letterbox, below the dialog controls. The dialog
    // sends ACTION_CANCEL here when a drag turns into paging or dismissal.
    static View playbackTarget(android.content.Context context,Runnable toggle){
        View target=new View(context);
        target.setContentDescription("暂停或继续播放");
        target.setOnClickListener(view->toggle.run());
        GestureDetector taps=new GestureDetector(context,new GestureDetector.SimpleOnGestureListener(){
            @Override public boolean onDown(MotionEvent event){return true;}
            @Override public boolean onSingleTapUp(MotionEvent event){
                return event.getEventTime()-event.getDownTime()<ViewConfiguration.getLongPressTimeout()
                    &&target.performClick();
            }
        });
        taps.setOnDoubleTapListener(null);
        target.setOnTouchListener((view,event)->{taps.onTouchEvent(event);return true;});
        return target;
    }
    // Keep the platform transport and its accessibility actions. VideoView's
    // default seek snaps to a sync frame, which may be seconds from the thumb.
    static class PreviewVideo extends VideoView {
        android.media.MediaPlayer decoder;
        boolean scrubbing,resume;
        PreviewVideo(Context context){super(context);}
        @Override public void seekTo(int ms){
            if(decoder==null){super.seekTo(ms);return;}
            int target=Math.max(0,Math.min(ms,getDuration()-1));
            decoder.seekTo(target,android.media.MediaPlayer.SEEK_CLOSEST);
        }
        void scrubTouch(int action){
            if(action==MotionEvent.ACTION_DOWN&&!scrubbing){
                scrubbing=true;
                resume=isPlaying();
                if(resume)pause();
            }else if(scrubbing&&(action==MotionEvent.ACTION_UP||action==MotionEvent.ACTION_CANCEL)){
                scrubbing=false;
                if(resume)start();
                resume=false;
            }
        }
        void bindSlider(View view){
            if(view instanceof SeekBar){
                view.setOnTouchListener((bar,event)->{
                    scrubTouch(event.getActionMasked());
                    return false; // Keep MediaController's progress and seek callbacks.
                });
            }else if(view instanceof ViewGroup group){
                for(int i=0;i<group.getChildCount();i++)bindSlider(group.getChildAt(i));
            }
        }
        @Override public void stopPlayback(){
            decoder=null;
            scrubbing=resume=false;
            super.stopPlayback();
        }
    }
    final class PreviewDialog extends Dialog {
        final ArrayList<JSONObject> items=new ArrayList<>();
        final FrameLayout content=new FrameLayout(Main.this);
        int index,generation;
        VideoView player;
        File previewClip;
        MediaController controls;
        Drawable animation;
        float downX,downY;
        boolean tracking,dragging,vertical,settling,resumeAfterDrag;
        boolean pageDragging(){return dragging||settling&&shift!=0;}
        void pauseForPage(){
            if(player==null)return;
            if(player.isPlaying()){
                resumeAfterDrag=true;
                player.pause();
            }
        }
        void finishDrag(){
            if(resumeAfterDrag&&player!=null)player.start();
            resumeAfterDrag=false;
        }
        FrameLayout pageView;
        ImageView before,after;
        android.animation.ValueAnimator slide;
        float shift;
        long began;
        PreviewDialog(Uri start,JSONObject fallback){
            super(Main.this,android.R.style.Theme_Material_NoActionBar_Fullscreen);
            JSONArray recent=galleryItems!=null&&"分享".equals(page)?galleryItems:db.array("recent");
            int found=-1;
            for(int g=0;g<recent.length();g++){
                JSONArray group=recent.optJSONObject(g).optJSONArray("items");
                if(group==null)continue;
                for(int i=0;i<group.length();i++){
                    JSONObject entry=group.optJSONObject(i);
                    if(entry==null||expired(entry))continue;
                    if(found<0&&start.toString().equals(entry.optString("uri"))
                            &&fallback.optString("id").equals(entry.optString("id")))found=items.size();
                    items.add(entry);
                }
            }
            if(found<0){items.clear();items.add(fallback);}else index=found;
            content.setBackgroundColor(Color.BLACK);
            setContentView(content);
            setVolumeControlStream(AudioManager.STREAM_MUSIC);
        }
        @Override protected void onStart(){
            super.onStart();
            Window window=getWindow();
            if(Build.VERSION.SDK_INT>=30){
                window.setDecorFitsSystemWindows(false);
                if(window.getInsetsController()!=null){
                    window.getInsetsController().setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                    window.getInsetsController().hide(WindowInsets.Type.systemBars());
                }
            }else window.getDecorView().setSystemUiVisibility(5894);
            displayItem(null);
        }
        @Override protected void onStop(){release();super.onStop();}
        void release(){
            generation++;
            if(slide!=null){slide.removeAllListeners();slide.cancel();slide=null;}
            resumeAfterDrag=settling=dragging=tracking=vertical=false;
            shift=0;
            if(controls!=null){controls.hide();controls=null;}
            if(player!=null){
                player.setOnPreparedListener(null);player.setOnErrorListener(null);
                player.stopPlayback();player=null;
            }
            if(previewClip!=null){previewClip.delete();previewClip=null;}
            if(animation instanceof Animatable anim)anim.stop();
            animation=null;
            if(pageView!=null)pageView.animate().cancel();
            content.removeAllViews();
        }
        ImageView neighbor(int at,int token){
            if(at<0||at>=items.size())return null;
            ImageView view=new ImageView(Main.this);
            view.setVisibility(View.INVISIBLE);
            content.addView(view,-1,-1);
            JSONObject entry=items.get(at);
            Uri uri=Uri.parse(entry.optString("uri"));
            thumbs.submit(()->{
                try{
                    Drawable cover;
                    if(entry.optBoolean("video")){
                        File file=media.find(entry,System.currentTimeMillis());
                        Bitmap b=file==null?loadCover(uri,entry):android.media.ThumbnailUtils.createVideoThumbnail(file,new Size(720,1280),null);
                        cover=new BitmapDrawable(getResources(),b);
                    }else cover=loadPicture(uri,entry);
                    if(cover instanceof BitmapDrawable bitmap)bitmap.getBitmap().prepareToDraw();
                    runOnUiThread(()->{if(token==generation)view.setImageDrawable(cover);});
                }catch(Exception ignored){}
            });
            return view;
        }
        void position(float dx){
            shift=dx;
            float span=content.getWidth()+dp(10);
            pageView.setTranslationX(dx);
            if(before!=null){before.setTranslationX(dx-span);before.setVisibility(View.VISIBLE);}
            if(after!=null){after.setTranslationX(dx+span);after.setVisibility(View.VISIBLE);}
        }
        void settle(int step){
            dragging=tracking=false;
            settling=true;
            slide=android.animation.ValueAnimator.ofFloat(shift,-step*(content.getWidth()+dp(10)));
            slide.setDuration(210);
            slide.setInterpolator(new android.view.animation.DecelerateInterpolator(1.6f));
            slide.addUpdateListener(a->position((float)a.getAnimatedValue()));
            slide.addListener(new android.animation.AnimatorListenerAdapter(){
                public void onAnimationEnd(android.animation.Animator a){
                    settling=false;slide=null;
                    if(step==0){finishDrag();return;}
                    // Present the final frame before VideoView tears down its decoder.
                    settling=true;
                    int token=generation;
                    content.postOnAnimation(()->{
                        if(token!=generation)return;
                        ImageView incoming=step>0?after:before;
                        Drawable cached=incoming.getDrawable();
                        incoming.setImageDrawable(null);
                        index+=step;
                        displayItem(cached);
                    });
                }
            });
            slide.start();
        }
        void settleVertical(boolean exit){
            vertical=tracking=false;
            settling=true;
            float target=exit?Math.copySign(content.getHeight(),pageView.getTranslationY()):0;
            pageView.animate().translationY(target).alpha(exit?0:1).setDuration(175)
                .setInterpolator(new android.view.animation.DecelerateInterpolator())
                .withEndAction(()->{settling=false;if(exit)dismiss();}).start();
        }
        @Override public boolean dispatchTouchEvent(MotionEvent e){
            if(settling)return true;
            switch(e.getActionMasked()){
                case MotionEvent.ACTION_DOWN:
                    downX=e.getX();downY=e.getY();began=e.getEventTime();
                    tracking=downY>dp(100)&&(player==null||downY<content.getHeight()-dp(110));
                    break;
                case MotionEvent.ACTION_POINTER_DOWN: case MotionEvent.ACTION_CANCEL:
                    tracking=false;
                    if(vertical){settleVertical(false);return true;}
                    if(dragging){settle(0);return true;}
                    break;
                case MotionEvent.ACTION_MOVE:
                case MotionEvent.ACTION_UP:
                    if(!tracking)break;
                    float dx=e.getX()-downX,dy=e.getY()-downY;
                    if(!dragging&&!vertical&&(previewStep(dx,dy,dp(10))!=0||previewStep(dy,dx,dp(10))!=0)){
                        vertical=Math.abs(dy)>Math.abs(dx);
                        dragging=!vertical;
                        if(dragging)pauseForPage();
                        if(controls!=null)controls.hide();
                        MotionEvent cancel=MotionEvent.obtain(e);
                        cancel.setAction(MotionEvent.ACTION_CANCEL);
                        super.dispatchTouchEvent(cancel);cancel.recycle();
                    }
                    if(vertical){
                        pageView.setTranslationY(dy);
                        pageView.setAlpha(Math.max(0.45f,1-Math.abs(dy)/Math.max(1,content.getHeight())));
                        if(e.getActionMasked()==MotionEvent.ACTION_UP)
                            settleVertical(dismissPreview(dx,dy,dp(60),e.getEventTime()-began));
                        return true;
                    }
                    if(dragging){
                        int width=content.getWidth();
                        float offset=Math.max(-width,Math.min(width,dx));
                        if(dx>0&&before==null||dx<0&&after==null)offset*=0.2f;
                        position(offset);
                        if(e.getActionMasked()==MotionEvent.ACTION_UP){
                            int step=pageStep(index,items.size(),dx,dy,width,dp(48),e.getEventTime()-began);
                            settle(step);
                        }
                        return true;
                    }
                    break;
            }
            super.dispatchTouchEvent(e);
            return true;
        }
        void togglePlayback(VideoView video,int token){
            if(token!=generation||video!=player||dragging||vertical||settling)return;
            if(video.isPlaying())video.pause();
            else video.start();
            if(controls!=null)controls.show(1800);
        }
        void playMotion(JSONObject item,int token,ImageView still){
            thumbs.submit(()->{
                File file=media.find(item,System.currentTimeMillis());
                if(file==null)return;
                try{
                    File clip=Motion.previewClip(file,getCacheDir());
                    if(clip==null)return;
                    runOnUiThread(()->{
                        if(token!=generation||isDestroyed()||!isShowing()){clip.delete();return;}
                        previewClip=clip;
                        VideoView v=player=new VideoView(Main.this);
                        pageView.addView(v,0,new FrameLayout.LayoutParams(-1,-1,Gravity.CENTER));
                        View target=playbackTarget(Main.this,()->togglePlayback(v,token));
                        pageView.addView(target,-1,-1);
                        v.setAudioAttributes(previewAudio());
                        v.setAudioFocusRequest(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT);
                        v.setOnInfoListener((m,what,extra)->{
                            if(token==generation&&what==android.media.MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START)
                                still.setImageDrawable(null);
                            return false;
                        });
                        v.setOnPreparedListener(m->{
                            if(token!=generation||player!=v)return;
                            m.setLooping(true);
                            if(pageDragging())resumeAfterDrag=true;else v.start();
                        });
                        v.setOnErrorListener((m,a,b)->{
                            if(token==generation&&player==v){
                                pageView.removeView(target);
                                still.setImageDrawable(animation);
                                pageView.removeView(v);player=null;resumeAfterDrag=false;
                                v.stopPlayback();clip.delete();previewClip=null;
                            }
                            return true;
                        });
                        v.setVideoPath(clip.getPath());
                    });
                }catch(IOException ignored){/* Keep the still visible. */}
            });
        }
        void showPicture(Drawable pic,ImageView image,JSONObject item,int token){
            animation=pic;image.setImageDrawable(pic);
            if(pic instanceof AnimatedImageDrawable animated)animated.setRepeatCount(AnimatedImageDrawable.REPEAT_INFINITE);
            if(pic instanceof Animatable a)a.start();
            else playMotion(item,token,image);
        }
        void shareCurrent(){
            if(settling||dragging||vertical||preparingShare||movieShare!=null||awaiting)return;
            JSONObject current=items.get(index);
            int token=generation;
            Uri source=Uri.parse(current.optString("uri"));
            if(controls!=null)controls.hide();
            String[] options={"分享源文件","分享到微信"};
            dialog("分享").setItems(options,(d,choice)->{
                if(token!=generation||items.get(index)!=current||settling||dragging||vertical)return;
                if(player!=null)player.pause();
                dispatch(new ArrayList<>(Collections.singletonList(source)),choice==1,Collections.singletonMap(source,current));
            }).setNegativeButton("取消",null).show();
        }
        void displayItem(Drawable cached){
            release();
            int token=generation;
            pageView=new FrameLayout(Main.this);
            content.addView(pageView,-1,-1);
            before=neighbor(index-1,token);after=neighbor(index+1,token);
            JSONObject item=items.get(index);
            Uri uri=Uri.parse(item.optString("uri"));
            if(item.optBoolean("video")){
                PreviewVideo v=new PreviewVideo(Main.this);
                player=v;
                pageView.addView(v,new FrameLayout.LayoutParams(-1,-1,Gravity.CENTER));
                if(cached!=null){
                    ImageView poster=new ImageView(Main.this);
                    poster.setImageDrawable(cached);pageView.addView(poster,-1,-1);
                    v.setOnInfoListener((m,what,extra)->{
                        if(what==android.media.MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START)poster.setVisibility(View.GONE);
                        return false;
                    });
                }
                v.setAudioAttributes(previewAudio());
                v.setAudioFocusRequest(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT);
                pageView.addView(playbackTarget(Main.this,()->togglePlayback(v,token)),-1,-1);
                if(showsPreviewControls(item)){
                    controls=new MediaController(Main.this){
                        @Override public void setAnchorView(View anchor){
                            super.setAnchorView(anchor);
                            v.bindSlider(this);
                        }
                    };
                    v.setMediaController(controls);controls.setAnchorView(v);
                }
                v.setOnPreparedListener(m->{
                    if(token!=generation)return;
                    v.decoder=m;
                    m.setLooping(true);
                    if(pageDragging())resumeAfterDrag=true;
                    else v.start();
                });
                boolean[] tried={false};
                v.setOnErrorListener((m,a,b)->{
                    if(token!=generation)return true;
                    v.decoder=null;
                    if(!tried[0]&&!"doucun".equals(uri.getScheme())){
                        tried[0]=true;v.post(()->{if(token==generation)v.setVideoURI(uri);});
                    }else toast("文件不可用，请重新下载");
                    return true;
                });
                thumbs.submit(()->{
                    File copy=media.find(item,System.currentTimeMillis());
                    runOnUiThread(()->{
                        if(token!=generation)return;
                        if(copy!=null)v.setVideoPath(copy.getPath());
                        else if("doucun".equals(uri.getScheme()))toast("缓存已过期，请重新下载");
                        else{tried[0]=true;v.setVideoURI(uri);}
                    });
                });
            }else{
                ImageView image=new ImageView(Main.this);pageView.addView(image,-1,-1);
                image.setOnClickListener(v->dismiss());
                // Non-video neighbors were decoded at full preview resolution.
                // Transfer the drawable instead of decoding the same motion photo twice.
                if(cached!=null){
                    showPicture(cached,image,item,token);
                }else thumbs.submit(()->{
                    try{
                        Drawable pic=loadPicture(uri,item);
                        runOnUiThread(()->{
                            if(token!=generation)return;
                            showPicture(pic,image,item,token);
                        });
                    }catch(Exception e){runOnUiThread(()->{if(token==generation)toast("文件不可用，请重新下载");});}
                });
            }
            addPreviewHeader();
        }
        void addPreviewHeader(){
            ImageButton back=new ImageButton(Main.this);
            back.setImageResource(R.drawable.gallery_back);
            back.setScaleType(ImageView.ScaleType.CENTER);
            back.setColorFilter(Color.WHITE);
            back.setBackground(null);
            back.setContentDescription("返回最近保存");
            click(back,()->{
                dismiss();
                if("主页".equals(page))openGallery(false);
            });
            FrameLayout.LayoutParams left=new FrameLayout.LayoutParams(dp(48),dp(46),Gravity.START|Gravity.TOP);
            left.setMargins(dp(14),dp(42),0,0);content.addView(back,left);
            TextView share=action("分享",this::shareCurrent);
            share.setTextColor(Color.WHITE);share.setBackground(shape(0x99000000,18));
            FrameLayout.LayoutParams right=new FrameLayout.LayoutParams(dp(76),dp(44),Gravity.END|Gravity.TOP);
            right.setMargins(0,dp(42),dp(14),0);content.addView(share,right);
            TextView count=label((index+1)+" / "+items.size(),15,Color.WHITE,true);
            count.setGravity(Gravity.CENTER);count.setBackground(shape(0x77000000,16));
            FrameLayout.LayoutParams pos=new FrameLayout.LayoutParams(dp(78),dp(34),Gravity.TOP|Gravity.CENTER_HORIZONTAL);
            pos.topMargin=dp(47);content.addView(count,pos);
        }
    }
    Drawable loadPicture(Uri uri,JSONObject item)throws Exception{
        ImageDecoder.OnHeaderDecodedListener sample=(decoder,info,src)->{
            Size size=info.getSize();decoder.setTargetSampleSize(Math.max(1,(Math.max(size.getWidth(),size.getHeight())+2047)/2048));
        };
        File file=media.find(item,System.currentTimeMillis());
        if(file!=null)try{return ImageDecoder.decodeDrawable(ImageDecoder.createSource(file),sample);}
        catch(Exception ignored){}
        if("doucun".equals(uri.getScheme()))throw new FileNotFoundException();
        return ImageDecoder.decodeDrawable(ImageDecoder.createSource(getContentResolver(),uri),sample);
    }
    void next(){awaiting=true;dispatch(new ArrayList<>(Collections.singletonList(queue.get(step))),queueWx);}
    MovieShare movieShare;
    void dispatch(ArrayList<Uri> list,boolean wx){
        dispatch(list,wx,new LinkedHashMap<>(selected));
    }
    void dispatch(ArrayList<Uri> list,boolean wx,Map<Uri,JSONObject> snapshot){
        if(movieShare!=null||preparingShare)return;
        preparingShare=true;
        AlertDialog wait=dialog("准备分享").setMessage("正在准备分享文件…").setCancelable(false).show();
        thumbs.submit(()->{
            ArrayList<Uri> ready=new ArrayList<>();
            Set<Uri> movies=new HashSet<>();
            try{
                for(Uri original:list){
                    JSONObject item=snapshot.get(original);
                    Uri source=media.forShare(original,item);
                    ready.add(source);
                    if(item.optBoolean("video"))movies.add(source);
                }
            }catch(Exception unavailable){
                runOnUiThread(()->{
                    preparingShare=false;awaiting=false;if(isDestroyed())return;wait.dismiss();
                    toast("第 "+(ready.size()+1)+" 项文件不可用，请重新下载，未发送任何项目");
                });
                return;
            }
            runOnUiThread(()->{
                preparingShare=false;if(isDestroyed())return;wait.dismiss();
                if(!resumed||isFinishing()){awaiting=false;return;}
                if(wx&&!movies.isEmpty()){
                    movieShare=new MovieShare(this,ready,movies);movieShare.start();
                }else launchShare(ready,wx);
            });
        });
    }
    void launchShare(ArrayList<Uri> list,boolean wx){
        if(list.isEmpty())return;
        String label=wx?"分享媒体":"分享原文件";
        try{
            boolean many=list.size()>1;
            Intent i=new Intent(many?Intent.ACTION_SEND_MULTIPLE:Intent.ACTION_SEND);
            String type=null;ClipData clips=null;
            for(Uri u:list){
                String mime=media.shareMime(u);
                if(mime==null)throw new FileNotFoundException();
                String kind=mime.startsWith("video/")?"video/*":"image/*";
                type=type==null?kind:type.equals(kind)?kind:"*/*";
                if(clips==null)clips=new ClipData("DouCun",new String[]{mime},new ClipData.Item(u));
                else clips.addItem(new ClipData.Item(u));
            }
            i.setType(many?type:media.shareMime(list.get(0)));
            i.setClipData(clips);i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            if(many)i.putParcelableArrayListExtra(Intent.EXTRA_STREAM,list);else i.putExtra(Intent.EXTRA_STREAM,list.get(0));
            if(wx)i.setPackage("com.tencent.mm");
            if(wx&&i.resolveActivity(getPackageManager())==null){i.setPackage(null);wx=false;toast("微信无法接收，已打开系统分享");}
            startActivityForResult(wx?i:Intent.createChooser(i,label),7);
        }catch(Exception e){awaiting=false;toast("无法分享，请重试或改用单项分享");}
    }
    void disconnect(){
        String tree=db.p.getString("tree","");
        db.p.edit().remove("tree").remove("reportFile").remove("exportState").apply();
        if(!tree.isEmpty())try{getContentResolver().releasePersistableUriPermission(Uri.parse(tree),3);}catch(Exception ignored){}
    }
    protected void onActivityResult(int request,int result,Intent data){
        super.onActivityResult(request,result,data);
        if(request==10&&result==RESULT_OK&&data!=null&&data.getData()!=null){
            try{
                Uri uri=data.getData();getContentResolver().takePersistableUriPermission(uri,data.getFlags()&3);
                if(!uri.toString().equals(db.p.getString("tree","")))disconnect();
                db.p.edit().putString("tree",uri.toString()).remove("reportFile").apply();
                Report.export(db);show(page);
            }catch(Exception e){toast("未能保存文件夹授权");}
        }
        if(request==9&&result==RESULT_OK&&data!=null){
            try(OutputStream out=getContentResolver().openOutputStream(data.getData())){
                JSONArray a=db.array("errors");
                for(int j=0;j<a.length();j++)out.write((a.optString(j)+"\n").getBytes("UTF-8"));
                toast("已导出");
            }catch(Exception e){toast("导出失败");}
        }
        if(request==7&&awaiting&&!queue.isEmpty()){
            awaiting=false;boolean last=step==queue.size()-1;
            dialog("第 "+(step+1)+" / "+queue.size()+" 项").setMessage("请确认是否已发送该项。")
                .setNegativeButton("结束",null).setNeutralButton("重试本项",(d,i)->next())
                .setPositiveButton(last?"完成":"分享下一项",(d,i)->{if(!last){step++;next();}}).show();
        }
    }
}
