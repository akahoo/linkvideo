package cn.lokmir.doucun;

import java.io.*;
import java.util.*;
import javax.imageio.ImageIO;
import org.junit.Test;
import org.json.*;
import static org.junit.Assert.*;

public class RecoveryTest {
    @Test public void queues()throws Exception{
        JSONArray input=new JSONArray("[{id:'1p'},{id:'1m'},{id:'2v'}]");
        JSONArray left=Tasks.remaining(input,Set.of("1p"));
        assertEquals(2,left.length());
        assertEquals("1m",Tasks.select(left,"1m").getJSONObject(0).getString("id"));
        assertEquals(0,Tasks.select(left,"1p").length());
        assertEquals(1,Tasks.remaining(left,Set.of("1m")).length());
    }
    @Test public void clipboard(){
        assertTrue(Tasks.newCopy("a",1,"a",2));
        assertFalse(Tasks.newCopy("a",1,"a",1));
        assertTrue(Tasks.newCopy("a",1,"b",1));
        assertFalse(Tasks.newCopy("a",1,null,2));
    }
    @Test public void canonical(){
        assertEquals("https://www.douyin.com/video/1234567890123",PublicPage.canonical("https://www.iesdouyin.com/share/video/1234567890123/?x=1"));
        assertNull(PublicPage.canonical("https://www.douyin.com/slides/1234567890123"));
        assertNull(PublicPage.canonical("https://invalid.example/note/1234567890123"));
    }
    @Test public void gifRoundtrip()throws Exception{
        ByteArrayOutputStream out=new ByteArrayOutputStream();
        Gif gif=new Gif(out,100,100,0);
        int[] colors=new Random(1).ints(10000).toArray();
        gif.frame(colors,100,100,120);
        Arrays.fill(colors,0xff0000);gif.frame(colors,100,100,80);gif.finish();
        var reader=ImageIO.getImageReadersByFormatName("gif").next();
        try(var in=ImageIO.createImageInputStream(new ByteArrayInputStream(out.toByteArray()))){
            reader.setInput(in);
            assertEquals(2,reader.getNumImages(true));
            assertEquals(100,reader.read(0).getWidth());
            assertEquals(0xffff0000,reader.read(1).getRGB(99,99));
        }finally{reader.dispose();}
    }
}
