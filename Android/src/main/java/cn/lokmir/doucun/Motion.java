package cn.lokmir.doucun;

import android.graphics.*;
import java.io.*;
import java.nio.file.Files;
import java.nio.charset.StandardCharsets;

final class Motion {
    // Use the actual paired clip, including any retry transcode, as the poster source.
    static long writePoster(File clip,File destination)throws IOException{
        android.media.MediaMetadataRetriever r=new android.media.MediaMetadataRetriever();
        try{
            r.setDataSource(clip.getPath());
            long ms=Long.parseLong(r.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION));
            if(ms<=0||ms>300000)throw new IOException("Invalid duration");
            long us=ms*500L;
            Bitmap frame=r.getScaledFrameAtTime(us,android.media.MediaMetadataRetriever.OPTION_CLOSEST,1920,1920);
            if(frame==null)throw new IOException("Missing poster frame");
            try(OutputStream out=new BufferedOutputStream(new FileOutputStream(destination))){
                if(!frame.compress(Bitmap.CompressFormat.JPEG,96,out))throw new IOException("Poster encoding");
            }finally{frame.recycle();}
            return us;
        }finally{r.release();}
    }
    // Read only the APP1 segment written by join, never scan arbitrary JPEG bytes for MP4 signatures.
    static long clipLength(RandomAccessFile in)throws IOException{
        if(in.length()<32||in.readInt()!=0xffd8ffe1)return 0;
        int size=in.readUnsignedShort()-2;
        if(size<=0||size>in.length()-24)return 0;
        byte[] bytes=new byte[size];in.readFully(bytes);
        String xml=new String(bytes,StandardCharsets.UTF_8);
        if(!xml.startsWith("http://ns.adobe.com/xap/1.0/\0")||!xml.contains("Camera:MotionPhoto='1'"))return 0;
        java.util.regex.Matcher offset=java.util.regex.Pattern.compile("Camera:MicroVideoOffset='([0-9]{1,9})'").matcher(xml);
        if(!offset.find())return 0;
        long length=Long.parseLong(offset.group(1)), start=in.length()-length;
        if(length<16||length>50L*1024*1024||start<in.getFilePointer()+2||
            !xml.contains("Item:Length='"+length+"'"))return 0;
        in.seek(start);
        int box=in.readInt();
        if(box<16||box>length||in.readInt()!=0x66747970)return 0;
        return length;
    }
    static boolean isLive(File image)throws IOException{
        try(RandomAccessFile in=new RandomAccessFile(image,"r")){return clipLength(in)>0;}
    }
    static File previewClip(File image,File directory)throws IOException{
        try(RandomAccessFile in=new RandomAccessFile(image,"r")){
            long length=clipLength(in);
            if(length==0)return null;
            in.seek(in.length()-length);
            File result=File.createTempFile("preview-motion-", ".mp4",directory);
            try(OutputStream out=new FileOutputStream(result)){
                byte[] buffer=new byte[65536];
                while(length>0){
                    int n=in.read(buffer,0,(int)Math.min(buffer.length,length));
                    if(n<=0||Thread.currentThread().isInterrupted())throw new InterruptedIOException();
                    out.write(buffer,0,n);length-=n;
                }
            }catch(IOException e){result.delete();throw e;}
            return result;
        }
    }

    static void join(File jpg,File clip,File dst)throws IOException{
        join(jpg,clip,dst,-1);
    }
    static void join(File jpg,File clip,File dst,long posterUs)throws IOException{
        try(RandomAccessFile file=new RandomAccessFile(clip,"r")){
            int size=file.readInt();
            if(size<16||size>clip.length()||file.readInt()!=0x66747970)throw new IOException("MP4 header");
        }
        String xmp="http://ns.adobe.com/xap/1.0/\0<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>"+
            "<rdf:Description rdf:about='' xmlns:Camera='http://ns.google.com/photos/1.0/camera/' xmlns:Container='http://ns.google.com/photos/1.0/container/' xmlns:Item='http://ns.google.com/photos/1.0/container/item/' Camera:MicroVideo='1' Camera:MicroVideoVersion='1' Camera:MicroVideoOffset='"+clip.length()+"' Camera:MotionPhoto='1' Camera:MotionPhotoVersion='1' Camera:MotionPhotoPresentationTimestampUs='"+posterUs+"'>"+
            "<Container:Directory><rdf:Seq><rdf:li rdf:parseType='Resource'><Container:Item Item:Mime='image/jpeg' Item:Semantic='Primary'/></rdf:li>"+
            "<rdf:li rdf:parseType='Resource'><Container:Item Item:Mime='video/mp4' Item:Semantic='MotionPhoto' Item:Length='"+clip.length()+"'/></rdf:li>"+
            "</rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>";
        byte[] meta=xmp.getBytes(StandardCharsets.UTF_8);
        try(DataInputStream in=new DataInputStream(new BufferedInputStream(new FileInputStream(jpg)));
            DataOutputStream out=new DataOutputStream(new BufferedOutputStream(new FileOutputStream(dst)))){
            if(in.readUnsignedShort()!=0xffd8)throw new IOException();
            out.writeShort(0xffd8);out.writeShort(0xffe1);out.writeShort(meta.length+2);out.write(meta);
            byte[] buf=new byte[65536];int n;
            while((n=in.read(buf))!=-1)out.write(buf,0,n);
            Files.copy(clip.toPath(),out);
        }
        try(RandomAccessFile file=new RandomAccessFile(dst,"r")){
            if(file.length()!=jpg.length()+4+meta.length+clip.length())throw new IOException("Motion length");
            file.seek(file.length()-clip.length()+4);
            if(file.readInt()!=0x66747970)throw new IOException("Motion offset");
        }
    }
}
