package cn.lokmir.doucun;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.media.*;
import android.net.Uri;
import android.os.*;
import java.net.*;
import java.io.*;
import java.util.*;
import org.json.*;

public class Transfer extends Service {
    static volatile boolean busy,stop,discard,refreshVideo;
    boolean redirectIssue;
    static volatile boolean refreshAlbum;
    boolean offline(){
        try{
            android.net.ConnectivityManager manager=getSystemService(android.net.ConnectivityManager.class);
            return manager!=null&&manager.getActiveNetwork()==null;
        }catch(RuntimeException unavailable){return false;}
    }
    void awaitNetwork()throws InterruptedException{
        if(!offline())return;
        status="网络已断开，等待恢复 · "+number+"/"+total;refresh();
        for(int tick=0;tick<120&&!stop&&offline();tick++)Thread.sleep(500);
        if(offline()&&!stop){stop=true;refreshAlbum=refreshVideo=false;}
    }
    static boolean storageFull(Throwable error){
        for(Throwable t=error;t!=null;t=t.getCause()){
            String s=String.valueOf(t.getMessage());
            if(s.contains("ENOSPC")||s.contains("No space left"))return true;
        }
        return false;
    }
    static String pageReport="";
    final FailureTrace trace=new FailureTrace();
    int separateMotion,exported,exportFailures;
    void autoExport(JSONObject saved){
        if(!db.shouldExportMedia(saved.optString("id")))return;
        try{exported+=new MediaCache(db).saveToAlbum(Collections.singletonList(saved));}
        catch(IOException|RuntimeException failed){
            exportFailures++;
            db.fail("自动存入相册失败 · "+failed.getClass().getSimpleName()+" · App 已缓存");
        }
    }
    static String saveMessage(int saved,int written){
        if(saved==0)return "未存入APP";
        if(written==0)return "已存入APP";
        return "已存入APP，已存入本地相册"+(saved==written?"":" "+written+" 项");
    }
    static String notificationMessage(int saved,int written){
        if(saved<=0)return "未存入APP";
        return "已存入 App "+saved+" 项"+(written>0?"，已存入本地相册 "+written+" 项":"");
    }
    static String downloadStatus(boolean video,int attempt){
        String media=video?"视频":"图片";
        return attempt<=1?"正在下载"+media:"正在重试下载"+media+"（第 "+(attempt-1)+" 次重试）";
    }
    int fileAttempts;
    String pairedId;
    private boolean framePoster,originalPoster;
    int pairedAttempts;
    static volatile int videoAttempts;
    static final Set<HttpURLConnection> connections=java.util.concurrent.ConcurrentHashMap.newKeySet();
    ImageAhead ahead;
    static JSONArray all;
    File cached;
    String cachedId;
    static void halt(boolean cancel){
        discard=cancel;stop=true;
        for(HttpURLConnection h:connections)new Thread(h::disconnect).start();
        status=cancel?"正在取消":"正在暂停";refresh();
    }
    static volatile String status="";
    static volatile Runnable changed;
    static JSONArray pending;
    static String work,agent,referer;
    Store db;
    NotificationManager nm;
    long sample,bytes;
    int number,total;
    static void refresh(){
        new Handler(Looper.getMainLooper()).post(()->{if(changed!=null)changed.run();});
    }
    static void begin(Activity a,JSONArray plan,String key,String ua,String page,String original,String only){
        pageReport=" · 恢复任务";
        begin(a,plan,key,ua,page,original,only,0);
    }
    static void begin(Activity a,JSONArray plan,String key,String ua,String page,String original,String only,int used){
        if(busy||plan.length()==0)return;
        all=plan;plan=Tasks.select(all,only);
        if(plan.length()==0)return;
        discard=false;refreshVideo=false;refreshAlbum=false;videoAttempts=used;
        busy=true;stop=false;pending=plan;work=key;agent=ua;referer=page;status="正在准备下载";
        new Store(a).checkpoint(all,key,page,"running",original);
        Intent i=new Intent(a,Transfer.class);
        try{
            a.startForegroundService(i);
        }catch(Exception e){busy=false;status="无法启动下载，请保持应用在前台并重试";}
        refresh();
    }
    public IBinder onBind(Intent i){return null;}
    Notification notice(String text,boolean done){
        PendingIntent open=PendingIntent.getActivity(this,0,new Intent(this,Main.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),PendingIntent.FLAG_IMMUTABLE);
        Notification.Builder b=new Notification.Builder(this,done?"result":"progress")
            .setSmallIcon(done?android.R.drawable.stat_sys_download_done:android.R.drawable.stat_sys_download)
            .setContentTitle("DouCun").setContentText(text).setContentIntent(open).setOnlyAlertOnce(true)
            .setAutoCancel(done).setOngoing(!done);
        if(!done)b.setProgress(total,number-1,false);
        else b.setStyle(new Notification.BigTextStyle().bigText(text));
        return b.build();
    }
    public int onStartCommand(Intent intent,int flags,int id){
        if(!busy||pending==null){stopSelf(id);return START_NOT_STICKY;}
        db=new Store(this);
        nm=getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel("progress","下载进度",NotificationManager.IMPORTANCE_LOW));
        nm.createNotificationChannel(new NotificationChannel("result","保存结果",NotificationManager.IMPORTANCE_DEFAULT));
        pairedId=null;pairedAttempts=0;separateMotion=exported=exportFailures=0;number=1;total=pending.length();
        try{startForeground(1,notice("正在保存作品",false));}
        catch(RuntimeException e){
            busy=false;status="后台服务受限，请检查系统后台权限后重试";db.checkpoint(all,work,referer,"paused");
            stopSelf(id);refresh();return START_NOT_STICKY;
        }
        new Thread(()->{
            Set<String> done=new HashSet<>();
            int ok=0,bad=0;
            String error="";
            ahead=new ImageAhead();
            for(number=1;number<=total&&!stop;number++){
                JSONObject task=pending.optJSONObject(number-1);
                try{
                    sample=SystemClock.elapsedRealtime();bytes=0;
                    status=total>1?"正在保存 "+number+"/"+total:"正在保存";refresh();
                    trace.reset();redirectIssue=false;
                    fileAttempts=0;
                    boolean prefetched=ahead.attempted(number);
                    File staged=ahead.take(number);
                    try{
                        if(!stop&&number%2==1&&number<total&&plain(task)&&plain(pending.optJSONObject(number))&&canOverlap()){
                            String url=pending.optJSONObject(number).optJSONArray("urls").optString(0);
                            ahead.start(number+1,getCacheDir(),file->download(url,file,false,true,null));
                        }
                        if(Tasks.MOVIE.equals(task.optString("id"))){
                            if(bad>0)throw new Problem("部分实况未完成，请补齐后重试合集");
                            saveCompilation(task);
                        }else save(task,staged,prefetched);
                    }finally{if(staged!=null)staged.delete();}
                    done.add(task.getString("id"));
                    db.checkpoint(Tasks.remaining(all,done),work,referer,"running");
                    ok++;
                }catch(Exception e){
                    if(stop)break;
                    ahead.slowDown();bad++;
                    if(storageFull(e)||(getFilesDir().getUsableSpace()>0&&getFilesDir().getUsableSpace()<8L*1024*1024)){
                        error="存储空间不足，请清理后继续";stop=true;refreshAlbum=refreshVideo=false;break;
                    }
                    if(redirectIssue&&!task.optBoolean("standalone")&&!task.optBoolean("retriedAlbum")
                            &&!work.isEmpty()&&work.equals(Parser.work(referer))){
                        try{task.put("retriedAlbum",true);refreshAlbum=true;}catch(JSONException ignored){}
                    }
                    refreshVideo=refreshAlbum||redirectIssue&&videoAttempts<Parser.MAX_ATTEMPTS&&!(e instanceof CacheProblem)&&all.length()==1&&task.optBoolean("standalone")&&!task.optBoolean("renewed")
                        &&!work.isEmpty()&&work.equals(Parser.work(referer));
                    error=e instanceof UnknownHostException?"DNS 解析失败":e instanceof Problem?e.getMessage():"网络或存储异常（"+e.getClass().getSimpleName()+"）";
                    if(fileAttempts>=Parser.MAX_ATTEMPTS)error="已尝试 "+Parser.MAX_ATTEMPTS+" 次，停止重试 · "+error;
                    db.fail(Tasks.label(task.optString("id"))+" · "+error+pageReport
                        +"\n备用地址 "+Math.max(0,task.optJSONArray("urls")==null?0:task.optJSONArray("urls").length()-1)
                        +" · "+(task.optBoolean("renewed")?"已刷新":refreshVideo?"准备刷新":"常规下载")
                        +" · 后台服务 开"+trace.summary());
                }
            }
            ahead.close();
            if(cached!=null)cached.delete();
            JSONArray left=Tasks.remaining(all,done);
            if(discard)db.clearTask();else db.checkpoint(left,work,referer,stop?"paused":"failed");
            String prefix=(stop?(discard?"已取消 · ":"已暂停 · "):"");
            String detail=(exportFailures>0?" · "+exportFailures+" 项未存入相册，请检查空间和权限后在分享页手动保存":"")
                +(separateMotion>0?" · "+separateMotion+" 项动态照片未合成，已尝试分别保存":"")+(bad>0?" · "+bad+" 项失败，"+error:"");
            String result=prefix+saveMessage(ok,exported)+detail;
            String notification=prefix+notificationMessage(ok,exported)+detail;
            new Handler(Looper.getMainLooper()).post(()->{
                stopForeground(STOP_FOREGROUND_REMOVE);
                try{if(!refreshVideo&&nm.areNotificationsEnabled())nm.notify(2,notice(notification,true));}catch(RuntimeException ignored){}
                status=result;all=null;pending=null;referer=null;busy=false;
                MediaCache.maintenance.execute(()->new MediaCache(db).sweep(false,false,System.currentTimeMillis()));
                stopSelf(id);refresh();
            });
        },"DouCunSave").start();
        return START_NOT_STICKY;
    }
    public void onTimeout(int startId,int fgsType){halt(false);stopSelf();}
    static class SizeProblem extends Problem {SizeProblem(){super("媒体过大");}}
    static class CacheProblem extends Problem {CacheProblem(String message){super(message);}}
    static class Problem extends IOException {Problem(String s){super(s);}}
    private boolean canOverlap(){
        try{
            if(number+1<total&&pending.getJSONObject(number+1).optString("id").endsWith("m"))return false;
            PowerManager power=getSystemService(PowerManager.class);
            return power!=null&&!power.isPowerSaveMode()&&power.getCurrentThermalStatus()<PowerManager.THERMAL_STATUS_MODERATE
                &&getCacheDir().getUsableSpace()>256L*1024*1024;
        }catch(Exception unavailable){return false;}
    }
    static boolean plain(JSONObject task){
        return task!=null&&!task.optBoolean("video",true)&&task.optString("id").endsWith("p")
            &&task.optJSONArray("urls")!=null&&task.optJSONArray("urls").length()>0;
    }
    private void saveCompilation(JSONObject task)throws Exception{
        status="正在生成实况合集视频";refresh();
        JSONArray slots=task.getJSONArray("slots"),recent=db.array("recent");
        Map<String,File> clips=new HashMap<>();
        MediaCache media=new MediaCache(db);
        for(int i=0;i<recent.length();i++){
            JSONObject group=recent.getJSONObject(i);
            if(!work.equals(group.optString("work")))continue;
            JSONArray items=group.getJSONArray("items");
            for(int j=0;j<items.length();j++){
                JSONObject item=items.getJSONObject(j);
                clips.put(item.getString("id"),media.find(item,System.currentTimeMillis()));
            }
            break;
        }
        List<File> ordered=new ArrayList<>();
        for(int i=0;i<slots.length();i++){
            File file=clips.get(slots.getString(i));
            if(file==null)throw new Problem("实况片段缓存缺失，请重新下载");
            ordered.add(file);
        }
        File output=new File(getCacheDir(),UUID.randomUUID()+".mp4");
        try{
            MovieShare.compileAlbum(this,ordered,output);
            MediaMetadataRetriever r=new MediaMetadataRetriever();
            long duration;
            try{
                r.setDataSource(output.getPath());
                duration=Long.parseLong(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION));
                if(duration<=0)
                    throw new IOException();
            }finally{r.release();}
            File copy=cacheDownload(output,"video/mp4");
            JSONObject saved=db.record(work,Tasks.MOVIE,Uri.parse("doucun://recent/"+copy.getName()),true,duration,copy,false,
                "silent:"+slots);
            autoExport(saved);
        }catch(Exception e){throw new Problem("合集生成失败，已保留实况，请检查可用空间");}
        finally{output.delete();}
    }
    void save(JSONObject task)throws Exception{save(task,null);}
    void save(JSONObject task,File staged)throws Exception{save(task,staged,staged!=null);}
    void save(JSONObject task,File staged,boolean prefetched)throws Exception{
        boolean video=task.getBoolean("video");
        JSONArray urls=task.getJSONArray("urls");
        // Recheck pending downloads persisted by earlier versions as well.
        if(video){
            urls=Parser.videoURLs(urls);
            if(urls.length()==0)redirectIssue=true;
        }
        if(task.optBoolean("standalone"))task.put("attempted",new JSONArray());
        if(video&&urls.length()>0){
            urls=Parser.current(urls,System.currentTimeMillis()/1000);
            if(urls.length()==0){
                redirectIssue=true;
                throw new Problem("视频地址已过期，请刷新作品");
            }
        }
        if(urls.length()==0)throw new Problem(video?"未取得普通播放地址，请刷新作品重试":"没有可用地址");
        boolean single=video&&task.optBoolean("standalone");

        Exception error=new Problem("没有可用地址");
        File tmp=staged!=null?staged:File.createTempFile("media",".part",getCacheDir());
        String id=task.getString("id");
        boolean reuse=cached!=null&&cached.isFile()&&id.equals(cachedId);
        if(reuse){tmp.delete();tmp=cached;cached=null;}
        try{
            int used=single?videoAttempts:id.equals(pairedId)?pairedAttempts:prefetched&&staged==null?1:0;
            fileAttempts=used;
            JSONArray plan=video?Parser.routes(urls,used):Parser.attempts(urls,used);
            boolean validated=false;
            PartialVideo partial=null;
            String previous=null;
            // A validated motion clip can still be saved separately after exhausting the download budget.
            if(reuse)plan=new JSONArray().put(urls.getString(0));
            for(int i=0;i<plan.length()&&!stop;i++){
                String entry=plan.getString(i);
                long startedAt=SystemClock.elapsedRealtime();
                trace.begin();
                try{
                    if(single&&redirectIssue&&i>0&&!task.optBoolean("renewed")
                            &&Parser.alternateLine(urls.getString(0),1)==null
                            &&!work.isEmpty()&&work.equals(Parser.work(referer)))break;
                    if(entry.equals(previous)){
                        Thread.sleep(400L<<Math.min(i,3));
                        if(stop)break;
                    }else partial=video?new PartialVideo():null;
                    previous=entry;
                    if(video&&Parser.expiration(entry)<=System.currentTimeMillis()/1000){
                        redirectIssue=true;
                        throw new Problem("视频地址已过期，请刷新作品");
                    }
                    if(!reuse){
                        fileAttempts++;
                        if(single){
                            task.getJSONArray("attempted").put(entry);
                            videoAttempts=fileAttempts;
                        }
                        status=downloadStatus(video,fileAttempts);refresh();
                        if(staged==null||i>0)download(entry,tmp,video,false,partial);
                    }
                    String mime;long duration=0;
                    if(video){
                        MediaMetadataRetriever r=new MediaMetadataRetriever();
                        try{
                            r.setDataSource(tmp.getPath());
                            if(!"yes".equals(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)))throw new Problem("视频无效");
                            duration=Long.parseLong(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION));
                            mime=r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE);
                            if(duration<=0||mime==null||!mime.toLowerCase(Locale.ROOT).startsWith("video/"))throw new Problem("视频格式不支持");
                        }finally{r.release();}
                    }else{
                        BitmapFactory.Options o=new BitmapFactory.Options();o.inJustDecodeBounds=true;
                        BitmapFactory.decodeFile(tmp.getPath(),o);mime=o.outMimeType;
                        if(o.outWidth<=0||o.outHeight<=0||mime==null||!mime.startsWith("image/"))throw new Problem("图片无效");
                    }
                    if(stop)throw new InterruptedIOException();
                    validated=true;
                    framePoster=originalPoster=false;
                    File copy=enhanced(tmp,video,mime,id,Parser.originalPhoto(entry));
                    Uri uri=Uri.parse("doucun://recent/"+copy.getName());
                    JSONObject saved=db.record(work,id,uri,video,duration,copy,framePoster,
                            originalPoster?"live-original":!video&&Parser.originalPhoto(entry)&&!framePoster?"original":null);
                    autoExport(saved);
                    new MediaCache(db).sweep(false,false,System.currentTimeMillis());
                    return;
                }catch(CacheProblem e){throw e;}
                catch(IOException|RuntimeException e){
                    if(db!=null&&db.on("logs"))trace.failed(fileAttempts,entry,e,SystemClock.elapsedRealtime()-startedAt,tmp.length());
                    error=e;
                    if(ahead!=null)ahead.slowDown();
                    if(validated||e instanceof SizeProblem||stop||storageFull(e))throw e;
                    if(e instanceof IOException&&!(e instanceof Problem))awaitNetwork();
                }
            }
            throw error;
        }finally{tmp.delete();}
    }
    File enhanced(File tmp,boolean video,String mime,String id,boolean original)throws Exception{
        if(!video&&mime.equals("image/webp")&&db.on("gif")){
            File gif=File.createTempFile("motion",".gif",getCacheDir());
            try{
                if(Motion.gif(tmp,gif)&&!stop)return cacheDownload(gif,"image/gif");
            }catch(Exception e){db.fail("GIF 转换失败，保留原图");}
            finally{gif.delete();}
        }
        if(!video&&id.endsWith("p")&&db.on("pair")&&number<total){
            JSONObject twin=pending.optJSONObject(number);
            String motion=id.substring(0,id.length()-1)+"m";
            if(motion.equals(twin.optString("id"))){
                JSONArray clips=Parser.current(Parser.videoURLs(twin.getJSONArray("urls")),System.currentTimeMillis()/1000);
                if(cached!=null)cached.delete();
                cached=null;cachedId=null;
                pairedId=motion;pairedAttempts=0;
                clips=Parser.routes(clips,0);
                String phase="动态片段下载";
                for(int attempt=0;attempt<3&&!stop;attempt++){
                    File combined=null,cover=null,converted=null;
                    try{
                        status="正在合成动态照片 "+(attempt+1)+"/3";refresh();
                        if(cachedId==null){
                            phase="动态片段下载";
                            if(clips.length()==0)throw new IOException();
                            if(cached==null)cached=File.createTempFile("clip",".part",getCacheDir());
                            pairedAttempts++;
                            download(clips.getString(attempt),cached,true);
                            phase="动态片段检测";
                            MediaMetadataRetriever r=new MediaMetadataRetriever();
                            try{
                                r.setDataSource(cached.getPath());
                                if(!"yes".equals(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)))throw new IOException();
                            }finally{r.release();}
                            cachedId=motion;
                        }
                        if(stop)throw new InterruptedIOException();
                        File clip=cached;
                        phase="动态视频转码";
                        if(attempt>0||cached.length()>50L*1024*1024){
                            converted=new File(getCacheDir(),UUID.randomUUID()+".mp4");
                            MovieShare.convertMotion(this,cached,converted,attempt==2);
                            clip=converted;
                        }
                        MovieShare.validate(clip);
                        if(clip.length()>50L*1024*1024)throw new IOException();
                        phase="动态封面转换";
                        File photo=tmp;
                        long posterUs=-1;
                        if(work.startsWith("xhs-")&&(!original||attempt==2)){
                            cover=File.createTempFile("frame",".jpg",getCacheDir());
                            posterUs=Motion.writePoster(clip,cover);
                            photo=cover;
                        }else if(!mime.equals("image/jpeg")||attempt>0){
                            cover=File.createTempFile("cover",".jpg",getCacheDir());
                            BitmapFactory.Options bounds=new BitmapFactory.Options();bounds.inJustDecodeBounds=true;
                            BitmapFactory.decodeFile(tmp.getPath(),bounds);
                            if((long)bounds.outWidth*bounds.outHeight>12000000||mime.equals("image/gif"))throw new IOException();
                            Bitmap b=BitmapFactory.decodeFile(tmp.getPath());
                            if(b==null)throw new IOException();
                            try(OutputStream o=new FileOutputStream(cover)){if(!b.compress(Bitmap.CompressFormat.JPEG,96,o))throw new IOException();}
                            finally{b.recycle();}
                            photo=cover;
                        }
                        phase="动态照片配对校验";
                        combined=File.createTempFile("motion",".jpg",getCacheDir());
                        Motion.join(photo,clip,combined,posterUs);
                        phase="动态照片嵌入视频识别";
                        try(FileInputStream input=new FileInputStream(combined)){
                            MediaMetadataRetriever verify=new MediaMetadataRetriever();
                            try{
                                verify.setDataSource(input.getFD(),combined.length()-clip.length(),clip.length());
                                if(!"yes".equals(verify.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)))throw new IOException();
                            }finally{verify.release();}
                        }
                        phase="动态照片缓存";
                        File result=cacheDownload(combined,"image/jpeg");
                        framePoster=posterUs>=0;
                        originalPoster=original&&!framePoster;
                        return result;
                    }catch(Exception e){
                        if(stop)throw new InterruptedIOException();
                        if(e instanceof SizeProblem)pairedAttempts=Parser.MAX_ATTEMPTS;
                        if(e instanceof CacheProblem||e instanceof SizeProblem||attempt==2){
                            separateMotion++;
                            db.fail(phase+"失败（第"+(attempt+1)+"次），改为分别保存");
                            break;
                        }
                    }finally{
                        if(combined!=null)combined.delete();
                        if(cover!=null)cover.delete();
                        if(converted!=null)converted.delete();
                    }
                }
            }
        }
        return cacheDownload(tmp,mime);
    }
    File cacheDownload(File tmp,String mime)throws Exception{
        if(stop)throw new InterruptedIOException();
        String ext=MediaCache.extension(mime);
        if(ext==null)throw new Problem("不支持的媒体格式");
        MediaCache media=new MediaCache(db);
        if(tmp.length()>media.limitGB()*MediaCache.GB)throw new CacheProblem("文件超过缓存上限，请调高上限后重试");
        File copy=media.keep(tmp,ext,tmp.getName().endsWith(".part")&&getCacheDir().equals(tmp.getParentFile()));
        if(copy==null)throw new CacheProblem("无法保存到 App，请检查可用空间");
        return copy;
    }
    void download(String raw,File file,boolean video)throws IOException{
        download(raw,file,video,false,null);
    }
    HttpURLConnection open(URL url)throws IOException{return SmartDns.open(url,db);}
    void download(String raw,File file,boolean video,boolean speculative,PartialVideo partial)throws IOException{
        long started=SystemClock.elapsedRealtime();
        boolean upgraded=false;
        // Only Parser.redirect can supply subsequent, validated delivery URLs.
        if(!Parser.allowed(raw,true))throw new Problem("媒体地址不支持");
        for(int hop=0;hop<=8;hop++){
            if(video&&Parser.expiration(raw)<=System.currentTimeMillis()/1000){
                if(!speculative)redirectIssue=true;
                throw new Problem("视频地址已过期，请刷新作品");
            }
            if(video && Parser.watermarked(java.net.URI.create(raw)))
                throw new Problem("跳转到了带水印的视频地址，请刷新作品重试");
            URL url=new URL(raw);
            HttpURLConnection h=open(url);
            h.setConnectTimeout(speculative?6000:12000);h.setReadTimeout(speculative?10000:20000);h.setInstanceFollowRedirects(false);
            h.setUseCaches(false);
            if(video)h.setRequestProperty("Cache-Control","no-cache");
            h.setRequestProperty("User-Agent",agent);
            h.setRequestProperty("Referer","https://"+Uri.parse(referer).getHost()+"/");
            h.setRequestProperty("Accept-Encoding","identity");
            long offset=file.length();
            boolean resume=partial!=null&&hop==0&&partial.validator(offset)!=null;
            if(resume){
                h.setRequestProperty("Range","bytes="+offset+"-");
                h.setRequestProperty("If-Range",partial.validator(offset));
            }
            connections.add(h);
            try{
                if(stop)throw new InterruptedIOException();
                int code=h.getResponseCode();
                if(!speculative&&db!=null&&db.on("logs"))trace.response(code,hop,raw);
                if(resume&&code!=206&&code!=200){
                    partial.reset();
                    if(code==416||code==412||code==400)throw new IOException("Range rejected");
                }
                if(code>=300&&code<400){
                    String location=h.getHeaderField("Location");
                    String next=Parser.redirect(raw,location,video,upgraded);
                    if(next==null){
                        if(!speculative)redirectIssue=video;
                        String host="";
                        try{
                            String to=new URL(url,location).getHost().toLowerCase(Locale.ROOT);
                            if(to.matches("[a-z0-9.-]{1,253}"))host=" · "+to;
                        }catch(Exception ignored){}
                        throw new Problem("下载跳转未通过安全检查（第 "+(hop+1)+" 跳"+host+"），请刷新作品地址");
                    }
                    if(location.trim().regionMatches(true,0,"http:",0,5)){
                        upgraded=true;if(!speculative)redirectIssue=true;
                    }
                    raw=next;continue;
                }
                if(!speculative&&(code==403||code==410))redirectIssue=true;
                if(code==429||code>=500)throw new IOException("服务暂不可用");
                boolean append=resume&&code==206;
                long len=h.getContentLengthLong();
                String etag=h.getHeaderField("ETag"),encoding=h.getContentEncoding();
                if(append){
                    if(!partial.matches(offset,etag,h.getHeaderField("Content-Range"),len,encoding)){
                        partial.reset();
                        throw new IOException("Invalid partial response");
                    }
                    len+=offset;
                }else if(code!=200)throw new Problem("HTTP "+code);
                long count=append?offset:0;
                if(!append&&partial!=null)partial.reset();
                try(InputStream in=h.getInputStream();OutputStream out=new FileOutputStream(file,append)){
                    if(!append&&partial!=null&&hop==0)partial.begin(etag,len,encoding);
                    byte[] data=new byte[65536];int n;
                    while((n=in.read(data))!=-1){
                        if(stop)throw new InterruptedIOException();
                        count+=n;
                        if(count>(video?500L:30L)*1024*1024)throw new SizeProblem();
                        out.write(data,0,n);
                        if(speculative){
                            if(SystemClock.elapsedRealtime()-started>20000)throw new SocketTimeoutException();
                            continue;
                        }
                        bytes+=n;
                        long now=SystemClock.elapsedRealtime();
                        if(now-sample>600){
                            status=(total>1?"正在保存 "+number+"/"+total:downloadStatus(video,fileAttempts))
                                +String.format(Locale.CHINA," · %.1f MB/s",bytes*1000.0/(now-sample)/1048576)
                                +(len>0?" · "+count*100/len+"%":"");
                            sample=now;bytes=0;
                            nm.notify(1,notice(status,false));
                            refresh();
                        }
                    }
                    if(count<1||(len>0&&len!=count))throw new IOException("下载不完整");
                }
                return;
            }finally{connections.remove(h);h.disconnect();}
        }
        throw new Problem("重定向次数过多");
    }
}
