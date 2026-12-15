package cn.lokmir.doucun;

import java.io.*;
import java.util.*;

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
}
