package cn.lokmir.doucun;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.graphics.drawable.AnimatedImageDrawable;
import android.media.MediaMetadataRetriever;
import android.net.Uri;
import android.provider.MediaStore;
import android.widget.*;
import androidx.core.content.FileProvider;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;

/** Single-file editor. Decode one frame at a time and measure actual encoded bytes. */
final class GifEditor {
    final Main host;
    final ExecutorService worker=Executors.newSingleThreadExecutor();
    final AlertDialog dialog;
    final LinearLayout box;
    final ImageView preview;
    final TextView info,range;
    final SeekBar start,end;
    final Spinner mode,speed,ratio,fps;
    final Button save,send;
    final Uri uri;
    volatile int revision;

    boolean initializing=true;
    File output;
    final Movie movie;
    static final float[] speeds={1,.5f,1.5f,2}, aspects={0,1,4f/3,16f/9};
    static final int[] limits={1000000,10000000,5000000,20000000};
    GifEditor(Main host,Uri uri,File gif,int position){
        this.host=host;this.uri=uri;
        movie=gif==null?null:Movie.decodeFile(gif.getPath());
        box=new LinearLayout(host);box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(host.dp(16),0,host.dp(16),host.dp(12));
        ScrollView scroll=new ScrollView(host);scroll.addView(box);
        preview=new ImageView(host);box.addView(preview,-1,host.dp(210));
        range=new TextView(host);box.addView(range);
        start=bar();end=bar();
        mode=options("微信表情 · 1 MB","高清 · 10 MB","高清 · 5 MB","高清 · 20 MB");
        speed=options("正常速度","0.5×","1.5×","2×");
        ratio=options("原比例","居中 1:1","居中 4:3","居中 16:9");
        fps=options("自动帧率","10 fps","15 fps","20 fps","30 fps");
        info=new TextView(host);box.addView(info);
        save=new Button(host);send=new Button(host);
        save.setText("保存到相册");send.setText("分享到微信");
        box.addView(save);box.addView(send);enable(false);
        save.setOnClickListener(v->saveCopy());
        send.setOnClickListener(v->{
            Uri u=FileProvider.getUriForFile(host,host.getPackageName()+".movies",output);
            output=null;host.launchShare(new ArrayList<>(Collections.singletonList(u)),true);dialogClose();
        });
        dialog=host.dialog(gif==null?"制作 GIF 动图":"压缩 GIF")
            .setView(scroll).setNegativeButton("关闭",null).create();
        dialog.setOnDismissListener(d->{revision++;worker.shutdownNow();clear();});
        dialog.show();
        worker.execute(()->{
            try{
                int ms;
                if(gif!=null)ms=movie==null?0:movie.duration();
                else try(MediaMetadataRetriever r=open()){ms=Integer.parseInt(r.extractMetadata(9));}
                if(ms<100)throw new IOException();
                host.runOnUiThread(()->{
                    if(!dialog.isShowing())return;
                    start.setMax(ms-100);end.setMax(ms);
                    int length=position<0?15000:3000;
                    int from=Math.max(0,Math.min(ms-length,position-1500));
                    start.setProgress(from);end.setProgress(Math.min(ms,from+length));
                    initializing=false;change();
                });
            }catch(Exception e){host.runOnUiThread(()->info.setText("无法读取动态片段，请重新下载")); }
        });
    }
    void dialogClose(){dialog.dismiss();}
    void enable(boolean enabled){save.setEnabled(enabled);send.setEnabled(enabled);}
    MediaMetadataRetriever open()throws IOException{
        MediaMetadataRetriever r=new MediaMetadataRetriever();
        try{r.setDataSource(host,uri);return r;}catch(RuntimeException e){r.release();throw e;}
    }
    SeekBar bar(){
        SeekBar b=new SeekBar(host);box.addView(b);
        b.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener(){
            public void onStartTrackingTouch(SeekBar b){}
            public void onStopTrackingTouch(SeekBar b){}
            public void onProgressChanged(SeekBar b,int p,boolean user){
                if(!user||initializing)return;
                if(b==start)end.setProgress(Math.min(p+15000,Math.max(end.getProgress(),p+100)));
                else end.setProgress(Math.min(start.getProgress()+15000,Math.max(p,start.getProgress()+100)));
                change();
            }
        });return b;
    }
    Spinner options(String... names){
        Spinner s=new Spinner(host);
        s.setAdapter(new ArrayAdapter<>(host,android.R.layout.simple_spinner_dropdown_item,names));
        box.addView(s,-1,host.dp(44));
        s.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener(){
            public void onNothingSelected(AdapterView<?> v){}
            public void onItemSelected(AdapterView<?> v,android.view.View row,int i,long id){if(!initializing)change();}
        });return s;
    }
    void clear(){
        if(preview.getDrawable() instanceof AnimatedImageDrawable a)a.stop();
        preview.setImageDrawable(null);
        if(output!=null)output.delete();output=null;
    }
    void change(){
        int token=++revision,from=start.getProgress(),to=end.getProgress();
        int cap=limits[mode.getSelectedItemPosition()];
        float rate=speeds[speed.getSelectedItemPosition()],aspect=aspects[ratio.getSelectedItemPosition()];
        int hz=new int[]{cap==limits[0]?15:24,10,15,20,30}[fps.getSelectedItemPosition()];
        range.setText(String.format(Locale.ROOT,"起点 %.2f 秒　终点 %.2f 秒 · 最长 15 秒",from/1000.,to/1000.));
        clear();enable(false);info.setText("正在优化动图…");
        box.postDelayed(()->{if(token==revision)worker.execute(()->{
            try(MediaMetadataRetriever r=movie==null?open():null){
                render(token,r,from,to,rate,aspect,hz,cap);
            }catch(Exception|OutOfMemoryError e){host.runOnUiThread(()->{
                if(token==revision)info.setText("生成失败，请缩短片段或提高体积上限");
            });}
        });},320);
    }
    void render(int token,MediaMetadataRetriever r,int from,int to,float rate,float aspect,int hz,int cap)throws Exception{
        int edge=cap==limits[0]?480:960;
        for(int attempt=0;attempt<10&&revision==token;attempt++){
            int count=Math.max(2,Math.min(300,Math.round((to-from)*hz/(1000*rate))));
            int delay=Math.max(2,Math.round((to-from)/(10*rate*count)));
            File folder=host.media.outgoing;folder.mkdirs();
            File file=new File(folder,UUID.randomUUID()+".gif");
            boolean keep=false;
            try{
                Gif encoder=null;
                int w=0,h=0;
                try(FileOutputStream stream=new FileOutputStream(file);BufferedOutputStream out=new BufferedOutputStream(stream)){
                    for(int i=0;i<count;i++){
                        if(token!=revision)return;
                        int t=from+(to-from)*i/count;
                        Bitmap src;
                        if(movie!=null){
                            movie.setTime(t);
                            src=Bitmap.createBitmap(movie.width(),movie.height(),Bitmap.Config.ARGB_8888);
                            movie.draw(new Canvas(src),0,0);
                        }else src=r.getScaledFrameAtTime(t*1000L,MediaMetadataRetriever.OPTION_CLOSEST,edge,edge);
                        if(src==null)throw new IOException();
                        int sw=src.getWidth(),sh=src.getHeight();
                        float a=aspect==0?(float)sw/sh:aspect;
                        int cw=Math.max(1,Math.min(sw,Math.round(sh*a))),ch=Math.max(1,Math.min(sh,Math.round(sw/a)));
                        if(encoder==null){
                            float scale=Math.min(1f,(float)edge/Math.max(cw,ch));
                            w=Math.max(1,Math.round(cw*scale));h=Math.max(1,Math.round(ch*scale));
                            encoder=new Gif(out,w,h,0);
                        }
                        Bitmap dst=Bitmap.createBitmap(w,h,Bitmap.Config.ARGB_8888);
                        int x=(sw-cw)/2,y=(sh-ch)/2;
                        new Canvas(dst).drawBitmap(src,new Rect(x,y,x+cw,y+ch),new Rect(0,0,w,h),new Paint(2));
                        src.recycle();
                        int[] pixels=new int[w*h];dst.getPixels(pixels,0,w,0,0,w,h);dst.recycle();
                        encoder.frame(pixels,w,h,delay*10);
                        if(file.length()>cap)break;
                    }
                    encoder.finish();
                }
                if(file.length()<=cap){
                    android.graphics.drawable.Drawable drawable=ImageDecoder.decodeDrawable(ImageDecoder.createSource(file));
                    String summary=String.format(Locale.ROOT,"%d × %d · %.1f fps · %d KB",w,h,100./delay,(file.length()+999)/1000);
                    host.runOnUiThread(()->{
                        if(token!=revision){file.delete();return;}
                        output=file;preview.setImageDrawable(drawable);
                        if(drawable instanceof AnimatedImageDrawable a)a.start();
                        info.setText(summary);enable(true);
                    });keep=true;return;
                }
            }finally{if(!keep)file.delete();}
            edge=Math.max(48,edge*3/4);
            if(attempt%2==1)hz=Math.max(6,hz*3/4);
        }
        throw new IOException();
    }
    void saveCopy(){
        File file=output;enable(false);dialog.setCancelable(false);
        for(int i=0;i<box.getChildCount();i++)box.getChildAt(i).setEnabled(false);
        dialog.getButton(-2).setEnabled(false);
        worker.execute(()->{
            ContentResolver cr=host.getContentResolver();Uri dest=null;boolean ok=false;
            try{
                ContentValues v=new ContentValues();
                v.put("_display_name",file.getName());v.put("mime_type","image/gif");
                v.put("relative_path","Pictures/DouCun");v.put("is_pending",1);
                dest=cr.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI,v);
                if(dest==null)throw new IOException();
                try(InputStream in=new FileInputStream(file);OutputStream out=cr.openOutputStream(dest)){
                    byte[] data=new byte[32768];int n;
                    while((n=in.read(data))>0)out.write(data,0,n);
                }
                v.clear();v.put("is_pending",0);
                ok=cr.update(dest,v,null,null)==1;
            }catch(Exception ignored){}
            if(!ok&&dest!=null)try{cr.delete(dest,null,null);}catch(Exception ignored){}
            String message=ok?"GIF 已保存到相册":"保存失败，请检查空间和权限";
            host.runOnUiThread(()->{dialog.setCancelable(true);
                for(int i=0;i<box.getChildCount();i++)box.getChildAt(i).setEnabled(true);
                dialog.getButton(-2).setEnabled(true);host.toast(message);enable(output!=null);});
        });
    }
}
