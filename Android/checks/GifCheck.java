package cn.lokmir.doucun;

import java.io.*;
import java.util.*;
import javax.imageio.ImageIO;
public class GifCheck {
    public static void main(String[] args)throws Exception{
        ByteArrayOutputStream out=new ByteArrayOutputStream();
        Gif gif=new Gif(out,100,100,0);
        int[] colors=new Random(1).ints(10000).toArray();
        gif.frame(colors,100,100,120);
        Arrays.fill(colors,0xff0000);gif.frame(colors,100,100,80);gif.finish();
        var reader=ImageIO.getImageReadersByFormatName("gif").next();
        try(var in=ImageIO.createImageInputStream(new ByteArrayInputStream(out.toByteArray()))){
            reader.setInput(in);
            if(reader.getNumImages(true)!=2)throw new AssertionError();
            if(reader.read(0).getWidth()!=100)throw new AssertionError();
            if(reader.read(1).getRGB(99,99)!=0xffff0000)throw new AssertionError();
        }finally{reader.dispose();}
    }
}
