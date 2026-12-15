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
    static volatile boolean busy,stop;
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
    static void begin(Activity a,JSONArray plan,String key,String ua,String page){
        if(busy)return;
        busy=true;stop=false;pending=plan;work=key;agent=ua;referer=page;status="正在准备下载";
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
        db=new Store(this);
        nm=getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel("progress","下载进度",NotificationManager.IMPORTANCE_LOW));
        nm.createNotificationChannel(new NotificationChannel("result","保存结果",NotificationManager.IMPORTANCE_DEFAULT));
        background=db.on("background");
        number=1;total=pending.length();
        if(background)startForeground(1,notice("正在保存作品",false));
        new Thread(()->{
            int ok=0,bad=0;
            String error="";
            sample=SystemClock.elapsedRealtime();
            for(number=1;number<=total&&!stop;number++){
                JSONObject task=pending.optJSONObject(number-1);
                try{
                    save(task);
                    ok++;
                }catch(Exception e){
                    if(stop)break;
                    bad++;
                    error=e instanceof Problem?e.getMessage():"网络或存储异常（"+e.getClass().getSimpleName()+"）";
                    db.fail("第 "+number+" 项 · "+error);
                }
            }
            String result=(stop?"已停止 · ":"")+"已保存 "+ok+" 项"+(bad>0?" · "+bad+" 项失败，"+error:"");
            new Handler(Looper.getMainLooper()).post(()->{
                if(background)stopForeground(STOP_FOREGROUND_REMOVE);
                if(db.on("notify")&&nm.areNotificationsEnabled())nm.notify(2,notice(result,true));
                status=result;pending=null;referer=null;busy=false;
                stopSelf(id);refresh();
            });
        },"DouCunSave").start();
        return START_NOT_STICKY;
    }
    public void onTimeout(int startId,int fgsType){stop=true;stopSelf();}
    static class Problem extends IOException {Problem(String s){super(s);}}
    void save(JSONObject task)throws Exception{
        boolean video=task.getBoolean("video");
        JSONArray urls=task.getJSONArray("urls");
        Exception error=new Problem("没有可用地址");
        File tmp=File.createTempFile("media",".part",getCacheDir());
        try{
            for(int i=0;i<urls.length()&&!stop;i++){
                try{
                    for(int attempt=0;;attempt++){
                        try{download(urls.getString(i),tmp,video);break;}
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
                    Uri uri=publish(tmp,video,mime);
                    db.record(work,task.getString("id"),uri,video,duration);
                    return;
                }catch(IOException|RuntimeException e){error=e;}
            }
            throw error;
        }finally{tmp.delete();}
    }
    Uri publish(File tmp,boolean video,String mime)throws Exception{
        String ext=android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(mime);
        if(ext==null)throw new Problem("不支持的媒体格式");
        ContentResolver cr=getContentResolver();
        ContentValues v=new ContentValues();
        v.put(MediaStore.MediaColumns.DISPLAY_NAME,"DouCun_"+System.currentTimeMillis()+"_"+number+"."+ext);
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
            return uri;
        }catch(Exception e){cr.delete(uri,null,null);throw e;}
    }
    void download(String raw,File file,boolean video)throws IOException{
        for(int hop=0;hop<7;hop++){
            if(!Parser.allowed(raw,true))throw new Problem("媒体地址不支持");
            URL url=new URL(raw);
            HttpURLConnection h=(HttpURLConnection)url.openConnection();
            h.setConnectTimeout(12000);h.setReadTimeout(20000);h.setInstanceFollowRedirects(false);
            h.setRequestProperty("User-Agent",agent);
            h.setRequestProperty("Referer","https://"+Uri.parse(referer).getHost()+"/");
            h.setRequestProperty("Accept-Encoding","identity");
            try{
                int code=h.getResponseCode();
                if(code>=300&&code<400){raw=new URL(url,h.getHeaderField("Location")).toString();continue;}
                if(code>=500)throw new IOException("服务暂不可用");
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
            }finally{h.disconnect();}
        }
        throw new Problem("重定向次数过多");
    }
}
