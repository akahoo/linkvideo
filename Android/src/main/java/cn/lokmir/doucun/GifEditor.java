package cn.lokmir.doucun;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.graphics.drawable.AnimatedImageDrawable;
import android.media.MediaMetadataRetriever;
import android.net.Uri;
import android.media.MediaPlayer;
import android.media.PlaybackParams;
import android.view.*;
import android.os.SystemClock;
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
    final FrameLayout stage;
    final Button generate;
    final ProgressBar progress;
    final View live;
    MediaPlayer player;
    boolean ready,encoding,seeking;
    SeekBar dragging;
    long anchor;
    int videoWidth,videoHeight;
    Movie previewMovie;
    final TextView info,range;
    final SeekBar start,end;
    final Spinner mode,speed,ratio,fps;
    final Button save,send;
    final Uri uri;
    volatile int revision;

    boolean initializing=true;
    File output;
    Movie movie;
    static final float[] speeds={1,.5f,1.5f,2}, aspects={0,1,4f/3,16f/9};
    static final int[] limits={1000000,10000000,5000000,20000000};
    GifEditor(Main host,Uri uri,File gif,int position){
        this.host=host;this.uri=uri;

        box=new LinearLayout(host);box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(host.dp(16),0,host.dp(16),host.dp(12));
        ScrollView scroll=new ScrollView(host);scroll.addView(box);
        stage=new FrameLayout(host);
        stage.setBackgroundColor(Color.BLACK);box.addView(stage,-1,host.dp(210));
        live=gif==null?videoView():movieView();
        stage.addView(live,new FrameLayout.LayoutParams(-1,-1,Gravity.CENTER));
        stage.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,or,ob)->{if(r-l!=or-ol||b-t!=ob-ot)fit();});
        preview=new ImageView(host);stage.addView(preview,-1,-1);
        info=new TextView(host);box.addView(info);
        progress=new ProgressBar(host,null,android.R.attr.progressBarStyleHorizontal);
        progress.setVisibility(View.GONE);box.addView(progress);
        generate=new Button(host);generate.setText("生成 GIF");generate.setEnabled(false);
        generate.setOnClickListener(v->{if(encoding){change();info.setText("已取消，调整后可重新生成");}else generate();});
        box.addView(generate);
        range=new TextView(host);box.addView(range);
        start=bar();end=bar();
        mode=options("微信表情 · 1 MB","高清 · 10 MB","高清 · 5 MB","高清 · 20 MB");
        speed=options("正常速度","0.5×","1.5×","2×");
        ratio=options("原比例","居中 1:1","居中 4:3","居中 16:9");
        fps=options("自动帧率","10 fps","15 fps","20 fps","30 fps");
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
        dialog.setOnDismissListener(d->{revision++;worker.shutdownNow();box.removeCallbacks(loop);releasePlayer();clear();});
        for(View v:new View[]{start,end,mode,speed,ratio,fps})v.setEnabled(false);
        dialog.show();
        box.post(loop);
        worker.execute(()->{
            try{
                int ms;
                if(gif!=null){
                    movie=Movie.decodeFile(gif.getPath());
                    previewMovie=Movie.decodeFile(gif.getPath());
                    ms=movie==null||previewMovie==null?0:movie.duration();
                }
                else try(MediaMetadataRetriever r=open()){ms=Integer.parseInt(r.extractMetadata(9));}
                if(ms<100)throw new IOException();
                host.runOnUiThread(()->{
                    if(!dialog.isShowing())return;
                    start.setMax(ms-100);end.setMax(ms);
                    int length=position<0?15000:3000;
                    int from=Math.max(0,Math.min(ms-length,position-1500));
                    start.setProgress(from);end.setProgress(Math.min(ms,from+length));
                    if(previewMovie!=null){videoWidth=previewMovie.width();videoHeight=previewMovie.height();}
                    initializing=false;generate.setEnabled(true);change();
                });
            }catch(Exception|OutOfMemoryError e){host.runOnUiThread(()->{
                if(dialog.isShowing())failure("读取原片段失败，请检查缓存或重新下载",e);
            });}
        });
    }
    void failure(String message,Throwable error){
        info.setText(message);
        host.db.fail("制作 GIF · "+message+" · "+error.getClass().getSimpleName(),"","");
    }
    void releasePlayer(){
        ready=false;seeking=false;
        if(player!=null){player.release();player=null;}
    }
    View videoView(){
        TextureView view=new TextureView(host);
        view.setSurfaceTextureListener(new TextureView.SurfaceTextureListener(){
            public void onSurfaceTextureAvailable(SurfaceTexture texture,int w,int h){
                Surface surface=new Surface(texture);
                try{
                    MediaPlayer mp=new MediaPlayer();player=mp;
                    mp.setSurface(surface);mp.setVolume(0,0);
                    mp.setOnSeekCompleteListener(p->{if(player==p)seeking=false;});
                    mp.setOnPreparedListener(p->{
                        if(player!=p)return;
                        videoWidth=p.getVideoWidth();videoHeight=p.getVideoHeight();ready=true;
                        if(!initializing&&output==null)restartPreview();
                    });
                    mp.setOnErrorListener((p,a,b)->{if(player==p)previewFailed();return true;});
                    mp.setDataSource(host,uri);mp.prepareAsync();
                }catch(Exception e){previewFailed();}finally{surface.release();}
            }
            public void onSurfaceTextureSizeChanged(SurfaceTexture s,int w,int h){}
            public void onSurfaceTextureUpdated(SurfaceTexture s){}
            public boolean onSurfaceTextureDestroyed(SurfaceTexture s){releasePlayer();return true;}
        });
        return view;
    }
    void previewFailed(){
        releasePlayer();
        if(!encoding&&output==null)info.setText("原片预览不可用，仍可尝试生成 GIF");
    }
    float rate(){return speeds[speed.getSelectedItemPosition()];}
    float aspect(){return aspects[ratio.getSelectedItemPosition()];}
    int cursor(){
        return dragging==end?Math.max(start.getProgress(),end.getProgress()-33):start.getProgress();
    }
    View movieView(){
        View view=new View(host){
            protected void onDraw(Canvas canvas){
                if(initializing||previewMovie==null||output!=null||encoding)return;
                int span=Math.max(1,end.getProgress()-start.getProgress());
                int t=dragging==null?start.getProgress()+(int)((SystemClock.uptimeMillis()-anchor)*rate())%span:cursor();
                previewMovie.setTime(t);
                canvas.scale((float)getWidth()/videoWidth,(float)getHeight()/videoHeight);
                previewMovie.draw(canvas,0,0);
            }
        };
        view.setLayerType(View.LAYER_TYPE_SOFTWARE,null);
        return view;
    }
    void fit(){
        if(initializing||videoWidth<=0||videoHeight<=0||stage.getWidth()==0)return;
        float a=aspect()==0?(float)videoWidth/videoHeight:aspect();
        int w=Math.min(stage.getWidth(),Math.round(stage.getHeight()*a));
        int h=Math.min(stage.getHeight(),Math.round(stage.getWidth()/a));
        float scale=Math.max((float)w/videoWidth,(float)h/videoHeight);
        int width=Math.round(scale*videoWidth),height=Math.round(scale*videoHeight);
        live.setLayoutParams(new FrameLayout.LayoutParams(width,height,Gravity.CENTER));
        int x=(width-w)/2,y=(height-h)/2;
        live.setClipBounds(new Rect(x,y,x+w,y+h));
    }
    void restartPreview(){
        anchor=SystemClock.uptimeMillis();fit();live.invalidate();
        if(!ready||encoding)return;
        try{
            if(player.isPlaying())player.pause();
            seeking=true;
            player.seekTo(cursor(),MediaPlayer.SEEK_CLOSEST);
            if(dragging==null){
                player.setPlaybackParams(new PlaybackParams().setSpeed(rate()));
                player.start();
            }
        }catch(RuntimeException e){previewFailed();}
    }
    final Runnable loop=new Runnable(){
        public void run(){
            if(!dialog.isShowing())return;
            if(!initializing&&!encoding&&output==null&&dragging==null){
                if(previewMovie!=null)live.invalidate();
                else if(ready&&!seeking)try{
                    if(player.getCurrentPosition()>=end.getProgress()||!player.isPlaying())restartPreview();
                }catch(RuntimeException e){previewFailed();}
            }
            box.postDelayed(this,40);
        }
    };
    void dialogClose(){dialog.dismiss();}
    void enable(boolean enabled){save.setEnabled(enabled);send.setEnabled(enabled);}
    MediaMetadataRetriever open()throws IOException{
        MediaMetadataRetriever r=new MediaMetadataRetriever();
        try{r.setDataSource(host,uri);return r;}catch(RuntimeException e){r.release();throw e;}
    }
    SeekBar bar(){
        SeekBar b=new SeekBar(host);box.addView(b);
        b.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener(){
            public void onStartTrackingTouch(SeekBar b){dragging=b;}
            public void onStopTrackingTouch(SeekBar b){dragging=null;if(output==null&&!initializing)restartPreview();}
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
            public void onItemSelected(AdapterView<?> v,android.view.View row,int i,long id){if(!initializing&&!encoding)change();}
        });return s;
    }
    void clear(){
        if(preview.getDrawable() instanceof AnimatedImageDrawable a)a.stop();
        preview.setImageDrawable(null);
        if(output!=null)output.delete();output=null;
    }
    void busy(boolean active){
        encoding=active;
        for(View v:new View[]{start,end,mode,speed,ratio,fps})v.setEnabled(!active);
        generate.setText(active?"取消生成":"生成 GIF");
        progress.setVisibility(active?View.VISIBLE:View.GONE);
        progress.setProgress(0);
    }
    void change(){
        revision++;busy(false);
        range.setText(String.format(Locale.ROOT,"起点 %.2f 秒　终点 %.2f 秒 · 最长 15 秒",start.getProgress()/1000.,end.getProgress()/1000.));
        clear();enable(false);live.setVisibility(View.VISIBLE);
        info.setText("原片预览 · 调整后点「生成 GIF」");
        restartPreview();
    }
    void generate(){
        int token=++revision,from=start.getProgress(),to=end.getProgress();
        int cap=limits[mode.getSelectedItemPosition()];
        float rate=rate(),aspect=aspect();
        int hz=new int[]{cap==limits[0]?15:24,10,15,20,30}[fps.getSelectedItemPosition()];
        clear();enable(false);busy(true);
        if(ready)try{if(player.isPlaying())player.pause();}catch(RuntimeException e){releasePlayer();}
        info.setText("正在生成 GIF · 0%");
        worker.execute(()->{
            try(MediaMetadataRetriever r=movie==null?open():null){
                render(token,r,from,to,rate,aspect,hz,cap);
            }catch(Exception|OutOfMemoryError e){host.runOnUiThread(()->{
                if(token!=revision)return;
                busy(false);restartPreview();
                failure(e instanceof FrameError?"无法读取所选画面，请移动起止点重试":
                    e instanceof LimitError?"动图仍超出上限，请缩短片段或提高体积上限":
                    e instanceof OutOfMemoryError?"可用内存不足，请缩短片段":
                    Transfer.storageFull(e)?"存储空间不足，请清理后重试":"动图编码失败，请检查源文件后重试",e);
            });}
        });
    }
    static class LimitError extends IOException{}
    static class FrameError extends IOException{}
    static int[] sampleTimes(int t,int from,int to){
        return new int[]{t,Math.max(from,t-40),Math.min(to-1,t+40),Math.max(from,t-100),Math.min(to-1,t+100)};
    }
    Bitmap frame(MediaMetadataRetriever r,int t,int from,int to,int edge,int token)throws FrameError{
        for(int time:sampleTimes(t,from,to)){
            if(token!=revision)throw new FrameError();
            try{
                Bitmap b=r.getScaledFrameAtTime(time*1000L,MediaMetadataRetriever.OPTION_CLOSEST,edge,edge);
                if(b!=null)return b;
            }catch(RuntimeException ignored){}
        }
        throw new FrameError();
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
                        }else src=frame(r,t,from,to,edge,token);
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
                        int percent=Math.min(99,(i+1)*100/count),pass=attempt+1;
                        host.runOnUiThread(()->{
                            if(token!=revision||!encoding)return;
                            progress.setProgress(percent);
                            info.setText("第 "+pass+" 轮编码 · "+percent+"%");
                        });
                        if(file.length()>cap)break;
                    }
                    if(token!=revision)return;
                    encoder.finish();
                }
                if(file.length()<=cap){
                    android.graphics.drawable.Drawable drawable=ImageDecoder.decodeDrawable(ImageDecoder.createSource(file));
                    String summary=String.format(Locale.ROOT,"%d × %d · %.1f fps · %d KB",w,h,100./delay,(file.length()+999)/1000);
                    host.runOnUiThread(()->{
                        if(token!=revision){file.delete();return;}
                        busy(false);live.setVisibility(View.INVISIBLE);output=file;preview.setImageDrawable(drawable);
                        if(drawable instanceof AnimatedImageDrawable a)a.start();
                        info.setText("生成完成 · 100% · "+summary);enable(true);
                    });keep=true;return;
                }
            }finally{if(!keep)file.delete();}
            edge=Math.max(48,edge*3/4);
            if(attempt%2==1)hz=Math.max(6,hz*3/4);
        }
        throw new LimitError();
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
                dialog.getButton(-2).setEnabled(true);if(!message.startsWith("GIF"))host.db.fail("GIF 存入相册失败","","");host.toast(message);enable(output!=null);});
        });
    }
}
