package cn.lokmir.doucun;

import android.graphics.*;
import java.io.*;
import java.nio.file.Files;
import java.nio.charset.StandardCharsets;

final class Motion {
    static int num(byte[] b,int i,int size){
        int v=0;for(int k=size-1;k>=0;k--)v=(v<<8)|(b[i+k]&255);return v;
    }
    static boolean tag(byte[] b,int i,String s){
        if(i<0||i+s.length()>b.length)return false;
        for(int k=0;k<s.length();k++)if(b[i+k]!=s.charAt(k))return false;
        return true;
    }
    static void le(byte[] b,int i,int n,int size){for(int k=0;k<size;k++){b[i+k]=(byte)n;n>>>=8;}}
    static boolean gif(File src,File dst)throws IOException{
        byte[] b=Files.readAllBytes(src.toPath());
        if(b.length<30||!tag(b,0,"RIFF")||!tag(b,8,"WEBP")||!tag(b,12,"VP8X")||(b[20]&2)==0)return false;
        int w=1+num(b,24,3),h=1+num(b,27,3);
        if((long)w*h>4000000)return false;
        double scale=Math.min(1.0,800.0/Math.max(w,h));
        int W=Math.max(1,(int)(w*scale)),H=Math.max(1,(int)(h*scale));
        Bitmap canvas=Bitmap.createBitmap(W,H,Bitmap.Config.ARGB_8888);
        Canvas c=new Canvas(canvas);
        int[] pixels=new int[W*H];int frames=0,loops=0;
        Paint paint=new Paint(Paint.FILTER_BITMAP_FLAG);
        c.drawColor(Color.WHITE);
        try(OutputStream out=new BufferedOutputStream(new FileOutputStream(dst))){
            Gif gif=null;
            for(int p=12;p+8<=b.length;){
                int len=num(b,p+4,4),q=p+8;
                if(len<0||len>b.length-q||Transfer.stop)return false;
                if(tag(b,p,"ANIM")&&len>=6)loops=num(b,q+4,2);
                if(tag(b,p,"ANMF")){
                    if(len<24||++frames>300||(long)frames*W*H>30000000)return false;
                    int x=2*num(b,q,3),y=2*num(b,q+3,3),fw=num(b,q+6,3)+1,fh=num(b,q+9,3)+1;
                    if(x+fw>w||y+fh>h)return false;
                    byte[] frame=new byte[30+len-16];
                    System.arraycopy(b,0,frame,0,30);
                    le(frame,4,frame.length-8,4);frame[20]=16;le(frame,24,fw-1,3);le(frame,27,fh-1,3);
                    System.arraycopy(b,q+16,frame,30,len-16);
                    BitmapFactory.Options o=new BitmapFactory.Options();o.inJustDecodeBounds=true;
                    BitmapFactory.decodeByteArray(frame,0,frame.length,o);
                    if(o.outWidth!=fw||o.outHeight!=fh)return false;
                    Bitmap pic=BitmapFactory.decodeByteArray(frame,0,frame.length);
                    if(pic==null)return false;
                    Rect area=new Rect(x*W/w,y*H/h,(x+fw)*W/w,(y+fh)*H/h);
                    paint.setColor(Color.WHITE);
                    if((b[q+15]&2)!=0)c.drawRect(area,paint);
                    c.drawBitmap(pic,null,area,paint);pic.recycle();
                    if(gif==null)gif=new Gif(out,W,H,loops);
                    canvas.getPixels(pixels,0,W,0,0,W,H);
                    gif.frame(pixels,W,H,num(b,q+12,3));
                    if((b[q+15]&1)!=0)c.drawRect(area,paint);
                }
                p=q+len+(len&1);
            }
            if(gif==null||frames<2)return false;
            gif.finish();return true;
        }finally{canvas.recycle();}
    }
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
    static File previewClip(File image,File directory)throws IOException{
        try(RandomAccessFile in=new RandomAccessFile(image,"r")){
            if(in.length()<32||in.readInt()!=0xffd8ffe1)return null;
            int size=in.readUnsignedShort()-2;
            if(size<=0||size>in.length()-24)return null;
            byte[] bytes=new byte[size];in.readFully(bytes);
            String xml=new String(bytes,StandardCharsets.UTF_8);
            if(!xml.startsWith("http://ns.adobe.com/xap/1.0/\0")||!xml.contains("Camera:MotionPhoto='1'"))return null;
            java.util.regex.Matcher offset=java.util.regex.Pattern.compile("Camera:MicroVideoOffset='([0-9]{1,9})'").matcher(xml);
            if(!offset.find())return null;
            long length=Long.parseLong(offset.group(1)), start=in.length()-length;
            if(length<16||length>50L*1024*1024||start<in.getFilePointer()+2||
                !xml.contains("Item:Length='"+length+"'"))return null;
            in.seek(start);
            int box=in.readInt();
            if(box<16||box>length||in.readInt()!=0x66747970)return null;
            in.seek(start);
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
