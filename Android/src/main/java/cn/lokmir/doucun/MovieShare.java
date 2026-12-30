package cn.lokmir.doucun;

import android.app.AlertDialog;
import android.media.MediaExtractor;
import android.media.MediaMetadataRetriever;
import android.media.MediaFormat;
import android.net.Uri;
import androidx.core.content.FileProvider;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MimeTypes;
import androidx.media3.effect.Presentation;
import androidx.media3.transformer.*;
import java.io.*;
import java.util.*;

// One export at a time. Only share the complete selection, in the user's order.
final class MovieShare {
    final Main owner;
    final ArrayList<Uri> items;
    final File directory;
    final ArrayList<File> temporary=new ArrayList<>();
    AlertDialog dialog;
    Transformer transformer;
    int index;
    boolean closed;
    final Set<Uri> movies;
    MovieShare(Main a,ArrayList<Uri> input,Set<Uri> videos){
        owner=a;items=new ArrayList<>(input);movies=videos;
        directory=new File(a.getCacheDir(),"wechat-movies");
    }
    void start(){
        dialog=owner.dialog("准备微信分享").setMessage("正在读取视频…")
            .setNegativeButton("取消",(d,i)->cancel()).setOnCancelListener(d->cancel()).show();
        File[] previous=directory.listFiles();
        if(previous!=null)for(File f:previous)
            if(f.lastModified()<System.currentTimeMillis()-86400000L)f.delete();
        next();
    }
    void next(){
        if(closed)return;
        try{
            while(index<items.size() && !movies.contains(items.get(index)))index++;
            if(index==items.size()){
                if(!owner.resumed||owner.isFinishing()){cancel();return;}
                closed=true;owner.movieShare=null;dialog.dismiss();
                owner.launchShare(items,true);return;
            }
            dialog.setMessage("正在生成兼容视频 · 第 "+(index+1)+" / "+items.size()+" 项");
            if(!directory.isDirectory()&&!directory.mkdirs())throw new IOException();
            File output=new File(directory,UUID.randomUUID()+".mp4");
            temporary.add(output);
            transformer=new Transformer.Builder(owner)
                .setVideoMimeType(MimeTypes.VIDEO_H264).setAudioMimeType(MimeTypes.AUDIO_AAC)
                .addListener(new Transformer.Listener(){
                    @Override public void onError(Composition c,ExportResult r,ExportException e){fail();}
                    @Override public void onCompleted(Composition c,ExportResult r){
                        if(closed)return;
                        transformer=null;
                        try{
                            validate(output);
                            items.set(index++,FileProvider.getUriForFile(owner,owner.getPackageName()+".movies",output));
                            next();
                        }catch(Exception e){fail();}
                    }
                }).build();
            Uri uri=items.get(index);
            EditedMediaItem.Builder item=new EditedMediaItem.Builder(MediaItem.fromUri(uri));
            MediaExtractor source=new MediaExtractor();
            try{
                source.setDataSource(owner,uri,null);
                for(int i=0;i<source.getTrackCount();i++){
                    MediaFormat f=source.getTrackFormat(i);
                    if(!f.getString(MediaFormat.KEY_MIME).startsWith("video/"))continue;
                    int w=f.getInteger(MediaFormat.KEY_WIDTH),h=f.getInteger(MediaFormat.KEY_HEIGHT);
                    if(f.getInteger(MediaFormat.KEY_ROTATION,0)%180!=0){int t=w;w=h;h=t;}
                    int target=height(w,h);
                    if(target<h)item.setEffects(new Effects(Collections.emptyList(),
                        Collections.singletonList(Presentation.createForHeight(target))));
                    break;
                }
            }finally{source.release();}
            transformer.start(item.build(),output.getAbsolutePath());
        }catch(Exception e){fail();}
    }
    // Called on the transfer worker. Transformer callbacks run on its application looper.
    static void convertMotion(android.content.Context context,File input,File output,boolean silent)throws Exception{
        EditedMediaItem item=new EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(input)))
            .setRemoveAudio(silent).setEffects(new Effects(Collections.emptyList(),
                Collections.singletonList(Presentation.createForHeight(silent?480:720)))).build();
        render(context,new Composition.Builder(new EditedMediaItemSequence.Builder(item).build()).build(),output,45000);
    }
    static void compileAlbum(android.content.Context context,List<File> sources,Uri music,File output)throws Exception{
        List<EditedMediaItem> clips=new ArrayList<>();
        int width=1080,height=1920;
        MediaMetadataRetriever meta=new MediaMetadataRetriever();
        try{
            meta.setDataSource(sources.get(0).getPath());
            int w=Integer.parseInt(meta.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH));
            int h=Integer.parseInt(meta.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT));
            if("90".equals(meta.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION))||
               "270".equals(meta.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION))){int t=w;w=h;h=t;}
            if(w>h){width=1920;height=1080;}else if(w==h)height=1080;
        }finally{meta.release();}
        for(File file:sources){
            clips.add(new EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(file))).setRemoveAudio(true)
                .setEffects(new Effects(Collections.emptyList(),Collections.singletonList(
                    Presentation.createForWidthAndHeight(width,height,Presentation.LAYOUT_SCALE_TO_FIT)))).build());
        }
        List<EditedMediaItemSequence> sequences=new ArrayList<>();
        sequences.add(new EditedMediaItemSequence.Builder(clips).build());
        if(music!=null){
            EditedMediaItem track=new EditedMediaItem.Builder(MediaItem.fromUri(music)).setRemoveVideo(true).build();
            sequences.add(new EditedMediaItemSequence.Builder(track).setIsLooping(true).build());
        }
        render(context,new Composition.Builder(sequences).build(),output,Math.max(90000L,clips.size()*20000L));
        validate(output);
        if(music!=null){
            MediaMetadataRetriever result=new MediaMetadataRetriever();
            try{
                result.setDataSource(output.getPath());
                if(!"yes".equals(result.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO)))throw new IOException();
            }finally{result.release();}
        }
    }
    private static void render(android.content.Context context,Composition composition,File output,long timeout)throws Exception{
        android.os.Handler handler=new android.os.Handler(android.os.Looper.getMainLooper());
        java.util.concurrent.CountDownLatch done=new java.util.concurrent.CountDownLatch(1);
        boolean[] success={false};
        Transformer[] active=new Transformer[1];
        handler.post(()->{
            try{
                active[0]=new Transformer.Builder(context)
                    .setVideoMimeType(MimeTypes.VIDEO_H264).setAudioMimeType(MimeTypes.AUDIO_AAC)
                    .addListener(new Transformer.Listener(){
                        @Override public void onError(Composition c,ExportResult r,ExportException e){done.countDown();}
                        @Override public void onCompleted(Composition c,ExportResult r){success[0]=true;done.countDown();}
                    }).build();
                active[0].start(composition,output.getAbsolutePath());
            }catch(RuntimeException e){done.countDown();}
        });
        try{
            long limit=android.os.SystemClock.elapsedRealtime()+timeout;
            while(!done.await(200,java.util.concurrent.TimeUnit.MILLISECONDS)){
                if(Transfer.stop||android.os.SystemClock.elapsedRealtime()>limit)throw new InterruptedIOException();
            }
            if(!success[0])throw new IOException("Motion export");
        }finally{
            if(done.getCount()!=0)handler.post(()->{
                if(active[0]!=null)active[0].cancel();
                output.delete();
            });
        }
    }
    static int height(int w,int h){
        double scale=Math.min(1d,Math.min(1280d/Math.max(w,h),720d/Math.min(w,h)));
        return Math.max(2,2*(int)(h*scale/2));
    }
    static void validate(File file)throws IOException{
        MediaExtractor check=new MediaExtractor();
        try{
            check.setDataSource(file.getAbsolutePath());
            boolean movie=false;
            for(int i=0;i<check.getTrackCount();i++){
                MediaFormat f=check.getTrackFormat(i);
                String mime=f.getString(MediaFormat.KEY_MIME);
                if(MimeTypes.VIDEO_H264.equals(mime)){
                    check.selectTrack(i);
                    movie=check.getSampleSize()>0;
                }
                if(mime.startsWith("audio/")&&!MimeTypes.AUDIO_AAC.equals(mime))throw new IOException();
            }
            if(!movie)throw new IOException();
        }finally{check.release();}
    }
    void fail(){
        if(closed)return;
        cancel();
        if(!owner.isFinishing()&&!owner.isDestroyed())
            owner.dialog("视频转换失败").setMessage("未发送任何项目，原件已保留。可改用「分享原文件」。")
                .setPositiveButton("知道了",null).show();
    }
    void cancel(){
        if(closed)return;
        closed=true;owner.awaiting=false;owner.movieShare=null;
        if(transformer!=null)transformer.cancel();
        if(dialog!=null)dialog.dismiss();
        for(File f:temporary)f.delete();
    }
}
