package cn.lokmir.doucun;
import org.junit.Test;
import java.io.*;
import java.nio.file.Files;
import static org.junit.Assert.*;

public class MotionTest {
    @Test public void previewReadsBothPosterEditionsAndRejectsTruncation()throws Exception{
        File dir=Files.createTempDirectory("motion-preview").toFile();
        File jpg=new File(dir,"still.jpg"),clip=new File(dir,"clip.mp4"),out=new File(dir,"out.jpg");
        try{
            Files.write(jpg.toPath(),new byte[]{-1,-40,-1,-39});
            assertFalse(Motion.isLive(jpg));
            assertNull(Motion.previewClip(jpg,dir));
            byte[] video=new byte[100000];
            video[3]=16;video[4]=102;video[5]=116;video[6]=121;video[7]=112;
            Files.write(clip.toPath(),video);
            for(long time:new long[]{-1,300000}){
                Motion.join(jpg,clip,out,time);
                assertTrue(Motion.isLive(out));
                File preview=Motion.previewClip(out,dir);
                assertNotNull(preview);
                try{assertArrayEquals(video,Files.readAllBytes(preview.toPath()));}finally{preview.delete();}
                try(RandomAccessFile f=new RandomAccessFile(out,"rw")){f.setLength(f.length()-1);}
                assertNull(Motion.previewClip(out,dir));
            }
        }finally{jpg.delete();clip.delete();out.delete();dir.delete();}
    }
    @Test public void rejectsNonVideoAndWritesExactOffset()throws Exception{
        File dir=Files.createTempDirectory("motion").toFile();
        File jpg=new File(dir,"still.jpg"),clip=new File(dir,"clip.mp4"),out=new File(dir,"out.jpg");
        try{
            Files.write(jpg.toPath(),new byte[]{-1,-40,-1,-39});
            Files.write(clip.toPath(),new byte[24]);
            assertThrows(IOException.class,()->Motion.join(jpg,clip,out));
            byte[] header={0,0,0,16,102,116,121,112,105,115,111,109,0,0,0,0};
            Files.write(clip.toPath(),header);
            Motion.join(jpg,clip,out);
            String data=new String(Files.readAllBytes(out.toPath()),java.nio.charset.StandardCharsets.ISO_8859_1);
            assertTrue(data.contains("MotionPhotoPresentationTimestampUs='-1'"));
            Motion.join(jpg,clip,out,816000);
            data=new String(Files.readAllBytes(out.toPath()),java.nio.charset.StandardCharsets.ISO_8859_1);
            assertTrue(data.contains("MotionPhotoPresentationTimestampUs='816000'"));
            assertTrue(data.contains("Item:Length='16'"));
            assertTrue(data.contains("Camera:MicroVideoOffset='16'"));
            assertEquals("ftyp",data.substring(data.length()-12,data.length()-8));
        }finally{jpg.delete();clip.delete();out.delete();dir.delete();}
    }
}
