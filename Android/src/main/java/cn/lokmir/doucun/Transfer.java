package cn.lokmir.doucun;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.media.*;
import android.net.Uri;
import android.os.*;
import android.provider.MediaStore;
import java.net.*;
import java.io.*;
import java.util.*;
import org.json.*;

public class Transfer extends Service {
    static volatile boolean busy,stop,discard,refreshVideo;
    boolean redirectIssue;
    static volatile HttpURLConnection active;
    static JSONArray all;
    File cached;
    File publishedCopy;
    String cachedId;
    static void halt(boolean cancel){
        discard=cancel;stop=true;
        HttpURLConnection h=active;
        if(h!=null)new Thread(h::disconnect).start();
        status=cancel?"正在取消":"正在暂停";refresh();
    }
    static volatile String status="";
    static volatile Runnable changed;
    static JSONArray pending;
    static String work,agent,referer;
    Store db;
    NotificationManager nm;
    boolean background;
    long sample,bytes;
    int number,total;
    static void refresh(){
        new Handler(Looper.getMainLooper()).post(()->{if(changed!=null)changed.run();});
    }
    static void begin(Activity a,JSONArray plan,String key,String ua,String page,String original,String only){
        if(busy||plan.length()==0)return;
        all=plan;plan=Tasks.select(all,only);
        if(plan.length()==0)return;
        discard=false;refreshVideo=false;
        busy=true;stop=false;pending=plan;work=key;agent=ua;referer=page;status="正在准备下载";
        new Store(a).checkpoint(all,key,page,"running",original);
        Intent i=new Intent(a,Transfer.class);
        try{
            if(new Store(a).on("background"))a.startForegroundService(i);else a.startService(i);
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
        if(!done && db.on("progress"))b.setProgress(total,number-1,false);
        return b.build();
    }
    public int onStartCommand(Intent intent,int flags,int id){
        if(!busy||pending==null){stopSelf(id);return START_NOT_STICKY;}
        db=new Store(this);
        nm=getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel("progress","下载进度",NotificationManager.IMPORTANCE_LOW));
        nm.createNotificationChannel(new NotificationChannel("result","保存结果",NotificationManager.IMPORTANCE_DEFAULT));
        background=db.on("background");
        number=1;total=pending.length();
        try{if(background)startForeground(1,notice("正在保存作品",false));}
        catch(RuntimeException e){
            busy=false;status="后台服务受限，请关闭后台下载后继续";db.checkpoint(all,work,referer,"paused");
            stopSelf(id);refresh();return START_NOT_STICKY;
        }
        new Thread(()->{
            Set<String> done=new HashSet<>();
            int ok=0,bad=0;
            String error="";
            sample=SystemClock.elapsedRealtime();
            for(number=1;number<=total&&!stop;number++){
                JSONObject task=pending.optJSONObject(number-1);
                try{
                    status="正在保存 "+number+"/"+total;refresh();
                    redirectIssue=false;
                    save(task);
                    done.add(task.getString("id"));
                    db.checkpoint(Tasks.remaining(all,done),work,referer,"running");
                    ok++;
                }catch(Exception e){
                    if(stop)break;
                    bad++;
                    refreshVideo=redirectIssue&&all.length()==1&&task.optBoolean("standalone")&&!task.optBoolean("renewed")
                        &&!work.isEmpty()&&work.equals(Parser.work(referer));
                    error=e instanceof Problem?e.getMessage():"网络或存储异常（"+e.getClass().getSimpleName()+"）";
                    db.fail(Tasks.label(task.optString("id"))+" · "+error);
                }
            }
            if(cached!=null)cached.delete();
            JSONArray left=Tasks.remaining(all,done);
            if(discard)db.clearTask();else db.checkpoint(left,work,referer,stop?"paused":"failed");
            String result=(stop?(discard?"已取消 · ":"已暂停 · "):"")+"已保存 "+ok+" 项"+(bad>0?" · "+bad+" 项失败，"+error:"");
            new Handler(Looper.getMainLooper()).post(()->{
                if(background)stopForeground(STOP_FOREGROUND_REMOVE);
                try{if(db.on("notify")&&nm.areNotificationsEnabled())nm.notify(2,notice(result,true));}catch(RuntimeException ignored){}
                status=result;all=null;pending=null;referer=null;active=null;busy=false;
                MediaCache.maintenance.execute(()->new MediaCache(db).sweep(false,false,System.currentTimeMillis()));
                stopSelf(id);refresh();
            });
        },"DouCunSave").start();
        return START_NOT_STICKY;
    }
    public void onTimeout(int startId,int fgsType){halt(false);stopSelf();}
    static class Problem extends IOException {Problem(String s){super(s);}}
    void save(JSONObject task)throws Exception{
        boolean video=task.getBoolean("video");
        JSONArray urls=task.getJSONArray("urls");
        // Recheck pending downloads persisted by earlier versions as well.
        if(video){
            urls=Parser.videoURLs(urls);
            if(urls.length()==0)redirectIssue=true;
        }
        if(urls.length()==0)throw new Problem(video?"未取得普通播放地址，请刷新作品重试":"没有可用地址");
        Exception error=new Problem("没有可用地址");
        File tmp=File.createTempFile("media",".part",getCacheDir());
        String id=task.getString("id");
        boolean reuse=cached!=null&&cached.isFile()&&id.equals(cachedId);
        if(reuse){tmp.delete();tmp=cached;cached=null;}
        try{
            for(int i=0;i<urls.length()&&!stop;i++){
                try{
                    for(int attempt=0;;attempt++){
                        try{if(!reuse||i>0)download(urls.getString(i),tmp,video);break;}
                        catch(IOException e){
                            if(e instanceof Problem||attempt>=2||stop)throw e;
                            Thread.sleep(400L<<attempt);
                        }
                    }
                    String mime;long duration=0;
                    if(video){
                        MediaMetadataRetriever r=new MediaMetadataRetriever();
                        try{
                            r.setDataSource(tmp.getPath());
                            if(!"yes".equals(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)))throw new Problem("视频无效");
                            duration=Long.parseLong(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION));
                            mime=r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE);
                            if(duration<=0||mime==null||!mime.startsWith("video/"))throw new Problem("视频格式不支持");
                        }finally{r.release();}
                    }else{
                        BitmapFactory.Options o=new BitmapFactory.Options();o.inJustDecodeBounds=true;
                        BitmapFactory.decodeFile(tmp.getPath(),o);mime=o.outMimeType;
                        if(o.outWidth<=0||o.outHeight<=0||mime==null||!mime.startsWith("image/"))throw new Problem("图片无效");
                    }
                    if(stop)throw new InterruptedIOException();
                    Uri uri=enhanced(tmp,video,mime,id);
                    db.record(work,task.getString("id"),uri,video,duration,publishedCopy);
                    if(publishedCopy!=null)MediaCache.maintenance.execute(()->new MediaCache(db).sweep(false,false,System.currentTimeMillis()));
                    return;
                }catch(IOException|RuntimeException e){error=e;}
            }
            throw error;
        }finally{tmp.delete();}
    }
    Uri enhanced(File tmp,boolean video,String mime,String id)throws Exception{
        if(!video&&mime.equals("image/webp")&&db.on("gif")){
            File gif=File.createTempFile("motion",".gif",getCacheDir());
            try{
                if(Motion.gif(tmp,gif)&&!stop)return publish(gif,false,"image/gif",false);
            }catch(Exception e){db.fail("GIF 转换失败，保留原图");}
            finally{gif.delete();}
        }
        if(!video&&id.endsWith("p")&&db.on("pair")&&number<total){
            JSONObject twin=pending.optJSONObject(number);
            String motion=id.substring(0,id.length()-1)+"m";
            if(motion.equals(twin.optString("id"))){
                File combined=File.createTempFile("motion",".jpg",getCacheDir());
                File cover=File.createTempFile("cover",".jpg",getCacheDir());
                try{
                    File photo=tmp;
                    if(!mime.equals("image/jpeg")){
                        BitmapFactory.Options bounds=new BitmapFactory.Options();bounds.inJustDecodeBounds=true;
                        BitmapFactory.decodeFile(tmp.getPath(),bounds);
                        if((long)bounds.outWidth*bounds.outHeight>12000000||mime.equals("image/gif"))throw new IOException();
                        Bitmap b=BitmapFactory.decodeFile(tmp.getPath());
                        if(b==null)throw new IOException();
                        try(OutputStream o=new FileOutputStream(cover)){if(!b.compress(Bitmap.CompressFormat.JPEG,96,o))throw new IOException();}
                        finally{b.recycle();}
                        photo=cover;
                    }
                    if(cached!=null)cached.delete();
                    cached=File.createTempFile("clip",".part",getCacheDir());cachedId=null;
                    download(twin.getJSONArray("urls").getString(0),cached,true);
                    MediaMetadataRetriever r=new MediaMetadataRetriever();
                    try{
                        r.setDataSource(cached.getPath());
                        if(!"video/mp4".equals(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE))||
                           !"yes".equals(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)))throw new IOException();
                    }finally{r.release();}
                    cachedId=motion;
                    if(cached.length()>50L*1024*1024)throw new IOException();
                    Motion.join(photo,cached,combined);
                    return publish(combined,false,"image/jpeg",true);
                }catch(Exception e){if(!stop)db.fail("动态照片配对失败，将分别保存");}
                finally{combined.delete();cover.delete();}
            }
        }
        return publish(tmp,video,mime,false);
    }
    Uri publish(File tmp,boolean video,String mime,boolean motion)throws Exception{
        if(stop)throw new InterruptedIOException();
        String ext=android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(mime);
        if(ext==null)throw new Problem("不支持的媒体格式");
        ContentResolver cr=getContentResolver();
        ContentValues v=new ContentValues();
        v.put(MediaStore.MediaColumns.DISPLAY_NAME,"DouCun_"+System.currentTimeMillis()+"_"+number+(motion?"MP.jpg":"."+ext));
        v.put(MediaStore.MediaColumns.MIME_TYPE,mime);
        v.put(MediaStore.MediaColumns.RELATIVE_PATH,(video?"Movies":"Pictures")+"/DouCun");
        v.put(MediaStore.MediaColumns.IS_PENDING,1);
        Uri uri=cr.insert(video?MediaStore.Video.Media.EXTERNAL_CONTENT_URI:MediaStore.Images.Media.EXTERNAL_CONTENT_URI,v);
        if(uri==null)throw new Problem("无法创建相册文件");
        try{
            try(InputStream in=new FileInputStream(tmp);OutputStream out=cr.openOutputStream(uri)){
                byte[] data=new byte[65536];int n;
                while((n=in.read(data))!=-1)out.write(data,0,n);
            }
            v.clear();v.put(MediaStore.MediaColumns.IS_PENDING,0);
            if(cr.update(uri,v,null,null)!=1)throw new Problem("相册写入失败");
        }catch(Exception e){cr.delete(uri,null,null);throw e;}
        publishedCopy=null;
        try{publishedCopy=new MediaCache(db).keep(tmp,ext);}
        catch(Exception ignored){db.p.edit().putBoolean("cacheMiss",true).apply();}
        return uri;
    }
    void download(String raw,File file,boolean video)throws IOException{
        boolean upgraded=false;
        // Only Parser.redirect can supply subsequent, validated delivery URLs.
        if(!Parser.allowed(raw,true))throw new Problem("媒体地址不支持");
        for(int hop=0;hop<=8;hop++){
            if(video && Parser.watermarked(java.net.URI.create(raw)))
                throw new Problem("跳转到了带水印的视频地址，请刷新作品重试");
            URL url=new URL(raw);
            HttpURLConnection h=(HttpURLConnection)url.openConnection();
            active=h;h.setConnectTimeout(12000);h.setReadTimeout(20000);h.setInstanceFollowRedirects(false);
            h.setUseCaches(false);
            if(video)h.setRequestProperty("Cache-Control","no-cache");
            h.setRequestProperty("User-Agent",agent);
            h.setRequestProperty("Referer","https://"+Uri.parse(referer).getHost()+"/");
            h.setRequestProperty("Accept-Encoding","identity");
            try{
                int code=h.getResponseCode();
                if(code>=300&&code<400){
                    String location=h.getHeaderField("Location");
                    String next=Parser.redirect(raw,location,video,upgraded);
                    if(next==null){
                        redirectIssue=video;
                        String host="";
                        try{
                            String to=new URL(url,location).getHost().toLowerCase(Locale.ROOT);
                            if(to.matches("[a-z0-9.-]{1,253}"))host=" · "+to;
                        }catch(Exception ignored){}
                        throw new Problem("下载跳转未通过安全检查（第 "+(hop+1)+" 跳"+host+"），请刷新作品地址");
                    }
                    if(location.trim().regionMatches(true,0,"http:",0,5)){
                        upgraded=true;redirectIssue=true;
                    }
                    raw=next;continue;
                }
                if(code==429||code>=500)throw new IOException("服务暂不可用");
                if(code!=200)throw new Problem("HTTP "+code);
                long count=0,len=h.getContentLengthLong();
                try(InputStream in=h.getInputStream();OutputStream out=new FileOutputStream(file)){
                    byte[] data=new byte[65536];int n;
                    while((n=in.read(data))!=-1){
                        if(stop)throw new InterruptedIOException();
                        count+=n;bytes+=n;
                        if(count>(video?500L:30L)*1024*1024)throw new Problem("媒体过大");
                        out.write(data,0,n);
                        long now=SystemClock.elapsedRealtime();
                        if(now-sample>600){
                            status=String.format(Locale.CHINA,"正在保存 %d/%d · %.1f MB/s",number,total,bytes*1000.0/(now-sample)/1048576)
                                +(len>0?" · "+count*100/len+"%":"");
                            sample=now;bytes=0;
                            if(background&&db.on("progress"))nm.notify(1,notice(status,false));
                            refresh();
                        }
                    }
                    if(count<1||(len>0&&len!=count))throw new IOException("下载不完整");
                }
                return;
            }finally{active=null;h.disconnect();}
        }
        throw new Problem("重定向次数过多");
    }
}
